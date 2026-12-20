//! Convert rename `WorkspaceEdit` results into the validated #79 proposal
//! model and revalidate them against current synced revisions.

use serde_json::Value;

use super::error::RenameError;
use crate::csharp::edits::{
    DocumentSnapshots, EditProposal, build_proposal, parse_workspace_edit,
};

/// Convert a rename `WorkspaceEdit` (including `documentChanges` across
/// projects and unsaved documents) into a validated multi-document proposal.
pub fn workspace_edit_proposal<S: DocumentSnapshots + ?Sized>(
    value: &Value,
    snapshots: &S,
) -> Result<EditProposal, RenameError> {
    let raw = parse_workspace_edit(value)?;
    build_proposal(&raw, snapshots).map_err(RenameError::Validation)
}

/// Re-check every affected document revision against the current synced state
/// before applying a reviewed rename.
pub fn revalidate_rename_proposal<S: DocumentSnapshots + ?Sized>(
    proposal: &EditProposal,
    snapshots: &S,
) -> Result<(), RenameError> {
    proposal
        .revalidate(snapshots)
        .map_err(RenameError::Validation)
}
