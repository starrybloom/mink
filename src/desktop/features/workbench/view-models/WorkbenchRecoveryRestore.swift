import Foundation

extension WorkbenchViewModel {
    /// Restores a recovered draft into a dirty tab without writing to disk
    /// (`#25`). The draft's identity is reused so later edits continue the
    /// same recovery lifetime and its revision history stays continuous.
    ///
    /// When the original path is gone or the draft was untitled, the tab opens
    /// untitled (`fileURL == nil`) and the draft's text is kept in memory until
    /// the user explicitly saves or discards it.
    ///
    /// - Returns: The document ID of the restored tab.
    @discardableResult
    public func restoreRecoveredDraft(
        recoveryID: String,
        documentID: String? = nil,
        fileName: String,
        text: String,
        fileURL: URL?,
        baseline: DocumentFile?,
        iconKind: WorkspaceTreeIconKind,
        breadcrumbs: [BreadcrumbSegment] = [],
        language: String? = nil,
        draftRevision: Int? = nil
    ) -> String {
        let model = self
        // Restoring the same draft again reuses the already-open tab and its
        // current edits rather than replacing them with the older snapshot.
        if let existing = model.openDocuments.first(where: { $0.recoveryID == recoveryID }) {
            if model.activeDocumentId != existing.id {
                model.activateDocument(existing.id)
            }
            return existing.id
        }

        let resolvedURL = fileURL
        let resolvedName = fileName.isEmpty ? "Untitled" : fileName

        // A clean tab for the same file becomes the recovered dirty tab.
        if let resolvedURL,
           let existing = model.openDocuments.first(where: { $0.fileURL == resolvedURL }) {
            var updated = existing
            updated.fileName = resolvedName
            updated.baseline = baseline
            updated.editableText = text
            updated.isDirty = true
            updated.recoveryID = recoveryID
            updated.recoveryRevision = max(updated.recoveryRevision, draftRevision ?? 0)
            updated.codeLines = []
            if let baseline {
                updated.encoding = baseline.encodingLabel
                updated.lineEnding = baseline.lineEndingLabel
            }
            updated.iconKind = iconKind
            if !breadcrumbs.isEmpty { updated.breadcrumbs = breadcrumbs }
            if let language, !language.isEmpty { updated.language = language }
            model.updateFile(updated, reloaded: true)
            model.activateDocument(updated.id)
            model.returnFocusToEditor()
            return updated.id
        }

        let emptyBaseline = try? DocumentFile(data: Data())
        let resolvedBaseline = resolvedURL == nil ? (baseline ?? emptyBaseline) : baseline
        let resolvedBreadcrumbs = breadcrumbs.isEmpty
            ? [
                BreadcrumbSegment(
                    id: "recovery-\(recoveryID)-bc-file",
                    icon: .fileCode,
                    title: resolvedName,
                    isCurrent: true
                ),
            ]
            : breadcrumbs

        var identifier = documentID ?? "recovered.\(recoveryID)"
        if model.documents[identifier] != nil {
            identifier = "recovered.\(UUID().uuidString)"
        }

        var document = WorkbenchDocument(
            id: identifier,
            fileName: resolvedName,
            iconKind: iconKind,
            breadcrumbs: resolvedBreadcrumbs,
            codeLines: [],
            encoding: resolvedBaseline?.encodingLabel ?? "UTF-8",
            lineEnding: resolvedBaseline?.lineEndingLabel ?? "LF",
            language: language,
            isDirty: true,
            recoveryID: recoveryID,
            recoveryRevision: draftRevision ?? 0
        )
        document.fileURL = resolvedURL
        document.baseline = resolvedBaseline
        document.editableText = text
        model.updateFile(document)
        model.openDocument(identifier)
        model.returnFocusToEditor()
        return identifier
    }
}
