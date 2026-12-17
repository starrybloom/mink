import Foundation

/// Pure state describing a window-owned Domain 14 transition presentation
/// (`#791`, `#800`, `#805–807`, `#809`).
public enum WorkbenchTransitionState: Sendable, Equatable {
    case saveBeforeClosing(documentId: String, documentName: String)
    case saveBeforeQuitting(
        documentId: String,
        documentName: String,
        relativePath: String?,
        remainingDirtyCount: Int,
        workspaceName: String
    )
    case recoverUnsavedEdits(documentId: String, documentName: String, timestamp: String)
    case openingWorkspace(
        operationId: UUID,
        targetName: String,
        completedProjects: Int,
        totalProjects: Int,
        statusText: String? = nil
    )
    case workspaceUnavailable(
        targetName: String,
        targetPath: String,
        currentWorkspaceName: String,
        folderDescription: String? = nil,
        recoveryMessage: String? = nil,
        diagnosticDetail: String? = nil,
        locateTitle: String = "Locate…"
    )

    /// Whether this transition blocks interaction with the owning window behind
    /// a subtle window-owned scrim (matching `SYeIo`, `DqopT`, and `zGij1`;
    /// `jBpdt` progress floats without a scrim).
    public var usesWindowScrim: Bool {
        switch self {
        case .saveBeforeClosing, .saveBeforeQuitting, .recoverUnsavedEdits, .workspaceUnavailable:
            return true
        case .openingWorkspace:
            return false
        }
    }
}

/// Action handlers wired into `WorkbenchTransitionDialogHost`.
public struct WorkbenchTransitionActions: Sendable {
    public var onDontSave: @MainActor @Sendable () -> Void
    public var onCancelClose: @MainActor @Sendable () -> Void
    public var onSaveAndClose: @MainActor @Sendable () -> Void

    public var onDiscardEdits: @MainActor @Sendable () -> Void
    public var onNotNow: @MainActor @Sendable () -> Void
    public var onReviewCopy: @MainActor @Sendable () -> Void

    public var onCancelOpening: @MainActor @Sendable () -> Void

    public var onStayInWorkspace: @MainActor @Sendable () -> Void
    public var onLocateWorkspace: @MainActor @Sendable () -> Void
    public var onTryAgainOpen: @MainActor @Sendable () -> Void

    public init(
        onDontSave: @escaping @MainActor @Sendable () -> Void = {},
        onCancelClose: @escaping @MainActor @Sendable () -> Void = {},
        onSaveAndClose: @escaping @MainActor @Sendable () -> Void = {},
        onDiscardEdits: @escaping @MainActor @Sendable () -> Void = {},
        onNotNow: @escaping @MainActor @Sendable () -> Void = {},
        onReviewCopy: @escaping @MainActor @Sendable () -> Void = {},
        onCancelOpening: @escaping @MainActor @Sendable () -> Void = {},
        onStayInWorkspace: @escaping @MainActor @Sendable () -> Void = {},
        onLocateWorkspace: @escaping @MainActor @Sendable () -> Void = {},
        onTryAgainOpen: @escaping @MainActor @Sendable () -> Void = {}
    ) {
        self.onDontSave = onDontSave
        self.onCancelClose = onCancelClose
        self.onSaveAndClose = onSaveAndClose
        self.onDiscardEdits = onDiscardEdits
        self.onNotNow = onNotNow
        self.onReviewCopy = onReviewCopy
        self.onCancelOpening = onCancelOpening
        self.onStayInWorkspace = onStayInWorkspace
        self.onLocateWorkspace = onLocateWorkspace
        self.onTryAgainOpen = onTryAgainOpen
    }
}

/// The five Domain 14 window transition reference scenarios (`SYeIo`/`q2OAZ`,
/// `DqopT`/`FkrTf`, `tn8ml`/`ApoPE`, `jBpdt`/`Nzvp7`, `zGij1`/`WFap0`).
public enum Domain14WorkbenchScenario: String, CaseIterable, Sendable {
    case saveBeforeClosing
    case recoverUnsavedEdits
    case inactiveWindow
    case openingWorkspace
    case workspaceUnavailable
}
