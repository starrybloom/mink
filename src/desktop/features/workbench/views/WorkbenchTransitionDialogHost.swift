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
    /// Active document name shown when closing a dirty background tab
    /// (`nv6Zw` / `p4mw2`), keeping the active document named in the message.
    public let backgroundActiveDocumentName: String?

    /// Exact Pencil window-owned sheet scrim tokens (`SYeIo`/`q2OAZ`, `DqopT`/`FkrTf`, `zGij1`/`WFap0`).
    public static let windowScrimColor = Color(lightHex: "#10162325", darkHex: "#05080D57")

    public init(
        transition: WorkbenchTransitionState?,
        actions: WorkbenchTransitionActions = WorkbenchTransitionActions(),
        backgroundActiveDocumentName: String? = nil
    ) {
        self.transition = transition
        self.actions = actions
        self.backgroundActiveDocumentName = backgroundActiveDocumentName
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
        WorkbenchTransitionDialogContentView(
            transition: transition,
            actions: actions,
            backgroundActiveDocumentName: backgroundActiveDocumentName
        )
    }
}

/// Reusable transition dialog content without the inline window scrim.
///
/// Shared by the inline `WorkbenchTransitionDialogHost` reference fixture and
/// the window-owned native sheet surface (`#800`).
@MainActor
public struct WorkbenchTransitionDialogContentView: View {
    public let transition: WorkbenchTransitionState
    public let actions: WorkbenchTransitionActions
    public let backgroundActiveDocumentName: String?

    public init(
        transition: WorkbenchTransitionState,
        actions: WorkbenchTransitionActions,
        backgroundActiveDocumentName: String? = nil
    ) {
        self.transition = transition
        self.actions = actions
        self.backgroundActiveDocumentName = backgroundActiveDocumentName
    }

    @ViewBuilder
    public var body: some View {
        switch transition {
        case let .saveBeforeClosing(_, documentName):
            if let activeName = backgroundActiveDocumentName, !activeName.isEmpty {
                saveBeforeClosingBackgroundDialog(
                    documentName: documentName,
                    activeDocumentName: activeName
                )
                .frame(width: MinkMetrics.dialogReferenceSize.width)
                .fixedSize(horizontal: false, vertical: true)
            } else {
                MinkWindowDialogView.confirmClose(
                    documentName: documentName,
                    onDontSave: actions.onDontSave,
                    onCancel: actions.onCancelClose,
                    onSave: actions.onSaveAndClose
                )
                .frame(width: MinkMetrics.dialogReferenceSize.width)
                .fixedSize(horizontal: false, vertical: true)
            }

        case let .saveBeforeQuitting(
            _,
            documentName,
            relativePath,
            remainingDirtyCount,
            workspaceName
        ):
            saveBeforeQuittingDialog(
                documentName: documentName,
                relativePath: relativePath,
                remainingDirtyCount: remainingDirtyCount,
                workspaceName: workspaceName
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

        case let .openingWorkspace(_, targetName, completedProjects, totalProjects, statusText):
            MinkProgressPanelView.openingWorkspace(
                name: targetName,
                completedProjects: completedProjects,
                totalProjects: totalProjects,
                statusText: statusText,
                onCancel: actions.onCancelOpening
            )
            .frame(
                width: MinkMetrics.progressPanelReferenceSize.width,
                height: MinkMetrics.progressPanelReferenceSize.height
            )

        case let .workspaceUnavailable(targetName, _, currentWorkspaceName, folderDescription, recoveryMessage, detail, locateTitle):
            MinkWindowDialogView.openFailed(
                targetName: targetName,
                currentWorkspaceName: currentWorkspaceName,
                folderDescription: folderDescription,
                recoveryMessage: recoveryMessage,
                locateTitle: locateTitle,
                onStay: actions.onStayInWorkspace,
                onLocate: actions.onLocateWorkspace,
                onTryAgain: actions.onTryAgainOpen
            )
            .accessibilityHint(detail ?? "")
            .frame(width: MinkMetrics.dialogReferenceSize.width)
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func saveBeforeClosingBackgroundDialog(
        documentName: String,
        activeDocumentName: String
    ) -> MinkWindowDialogView {
        MinkWindowDialogView(
            icon: .filePenLine,
            iconTint: MinkPalette.link,
            title: "Save changes to “\(documentName)”?",
            message: "If you don’t save, your changes to this file will\nbe lost. \(activeDocumentName) will stay open.",
            leadingAction: MinkWindowDialogAction(
                title: "Don’t Save",
                role: .destructive,
                accessibilityIdentifier: "dialog.confirmClose.dontSave",
                action: actions.onDontSave
            ),
            secondaryAction: MinkWindowDialogAction(
                title: "Cancel",
                role: .secondary,
                accessibilityIdentifier: "dialog.confirmClose.cancel",
                action: actions.onCancelClose
            ),
            primaryAction: MinkWindowDialogAction(
                title: "Save",
                role: .primary,
                accessibilityIdentifier: "dialog.confirmClose.save",
                action: actions.onSaveAndClose
            ),
            accessibilityIdentifierPrefix: "dialog.confirmClose"
        )
    }

    private func saveBeforeQuittingDialog(
        documentName: String,
        relativePath: String?,
        remainingDirtyCount: Int,
        workspaceName: String
    ) -> MinkWindowDialogView {
        let message: String
        if remainingDirtyCount <= 0 {
            let workspace = workspaceName.isEmpty ? "workspace" : workspaceName
            message = "This is the last unsaved file in \(workspace).\nCancel to keep Mink open."
        } else {
            let path = relativePath?.isEmpty == false ? relativePath! : documentName
            let otherLine = remainingDirtyCount == 1
                ? "One other file has unsaved changes."
                : "\(remainingDirtyCount) other files have unsaved changes."
            message = "Save \(path) before quitting Mink.\n\(otherLine)"
        }

        return MinkWindowDialogView(
            icon: .filePenLine,
            iconTint: MinkPalette.link,
            title: "Save changes to “\(documentName)”?",
            message: message,
            leadingAction: MinkWindowDialogAction(
                title: "Don’t Save",
                role: .destructive,
                accessibilityIdentifier: "dialog.saveBeforeQuitting.dontSave",
                action: actions.onDontSave
            ),
            secondaryAction: MinkWindowDialogAction(
                title: "Cancel",
                role: .secondary,
                accessibilityIdentifier: "dialog.saveBeforeQuitting.cancel",
                action: actions.onCancelClose
            ),
            primaryAction: MinkWindowDialogAction(
                title: "Save",
                role: .primary,
                accessibilityIdentifier: "dialog.saveBeforeQuitting.save",
                action: actions.onSaveAndClose
            ),
            accessibilityIdentifierPrefix: "dialog.saveBeforeQuitting"
        )
    }
}

/// Window-owned native sheet surface for a consequential transition decision
/// (`#800`). Escape cancels through `onCancel` without invoking destructive
/// actions.
@MainActor
public struct WorkbenchTransitionSheetSurface: View {
    public let transition: WorkbenchTransitionState
    public let actions: WorkbenchTransitionActions
    public let backgroundActiveDocumentName: String?
    public let onCancel: @MainActor @Sendable () -> Void

    public init(
        transition: WorkbenchTransitionState,
        actions: WorkbenchTransitionActions,
        backgroundActiveDocumentName: String? = nil,
        onCancel: @escaping @MainActor @Sendable () -> Void
    ) {
        self.transition = transition
        self.actions = actions
        self.backgroundActiveDocumentName = backgroundActiveDocumentName
        self.onCancel = onCancel
    }

    public var body: some View {
        WorkbenchTransitionDialogContentView(
            transition: transition,
            actions: actions,
            backgroundActiveDocumentName: backgroundActiveDocumentName
        )
        .onExitCommand {
            onCancel()
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("workbench.transition.sheet")
    }
}
