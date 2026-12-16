import MinkDesignSystem
import SwiftUI

/// Centers a window-owned Domain 14 dialog (`388x146`) or workspace-opening
/// progress panel (`368x96`) inside the owning Workbench window.
///
/// Confirmation, recovery, and open-failed sheets sit above a subtle window
/// scrim (`#05080D57` Dark / `#10162325` Light) scoped strictly to the owning
/// window; bounded progress floats directly over live chrome without a scrim.
@MainActor
public struct WorkbenchTransitionDialogHost: View {
    public let transition: WorkbenchTransitionState?
    public let actions: WorkbenchTransitionActions

    /// Exact Pencil window-owned sheet scrim tokens (`SYeIo`/`q2OAZ`, `DqopT`/`FkrTf`, `zGij1`/`WFap0`).
    public static let windowScrimColor = Color(lightHex: "#10162325", darkHex: "#05080D57")

    public init(
        transition: WorkbenchTransitionState?,
        actions: WorkbenchTransitionActions = WorkbenchTransitionActions()
    ) {
        self.transition = transition
        self.actions = actions
    }

    public var body: some View {
        if let transition {
            ZStack(alignment: .center) {
                if transition.usesWindowScrim {
                    Rectangle()
                        .fill(Self.windowScrimColor)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .accessibilityHidden(true)
                }

                overlayContent(for: transition)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("workbench.transition.host")
        }
    }

    @ViewBuilder
    private func overlayContent(for transition: WorkbenchTransitionState) -> some View {
        switch transition {
        case let .saveBeforeClosing(_, documentName):
            MinkWindowDialogView.confirmClose(
                documentName: documentName,
                onDontSave: actions.onDontSave,
                onCancel: actions.onCancelClose,
                onSave: actions.onSaveAndClose
            )
            .frame(width: MinkMetrics.dialogReferenceSize.width)
            .fixedSize(horizontal: false, vertical: true)

        case let .recoverUnsavedEdits(_, documentName, timestamp):
            MinkWindowDialogView.recoverEdits(
                documentName: documentName,
                timestamp: timestamp,
                onDiscard: actions.onDiscardEdits,
                onNotNow: actions.onNotNow,
                onReviewCopy: actions.onReviewCopy
            )
            .frame(width: MinkMetrics.dialogReferenceSize.width)
            .fixedSize(horizontal: false, vertical: true)

        case let .openingWorkspace(_, targetName, completedProjects, totalProjects):
            MinkProgressPanelView.openingWorkspace(
                name: targetName,
                completedProjects: completedProjects,
                totalProjects: totalProjects,
                onCancel: actions.onCancelOpening
            )
            .frame(
                width: MinkMetrics.progressPanelReferenceSize.width,
                height: MinkMetrics.progressPanelReferenceSize.height
            )

        case let .workspaceUnavailable(targetName, _, currentWorkspaceName, folderDescription):
            MinkWindowDialogView.openFailed(
                targetName: targetName,
                currentWorkspaceName: currentWorkspaceName,
                folderDescription: folderDescription,
                onStay: actions.onStayInWorkspace,
                onLocate: actions.onLocateWorkspace,
                onTryAgain: actions.onTryAgainOpen
            )
            .frame(width: MinkMetrics.dialogReferenceSize.width)
            .fixedSize(horizontal: false, vertical: true)
        }
    }
}
