//! Classify `codeAction/resolve` results and convert supported workspace
//! edits into the validated multi-document proposal model.

use serde_json::Value;

use super::error::CodeActionError;
use crate::csharp::edits::{
    DocumentSnapshots, EditProposal, RawDocumentEdit, WorkspaceEditError, build_proposal,
    parse_workspace_edit,
};

/// A resolved action whose impact the review can represent.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ResolvedCodeAction {
    pub title: Option<String>,
    pub kind: Option<String>,
    pub edits: Vec<RawDocumentEdit>,
}

fn map_workspace_edit_error(error: WorkspaceEditError) -> CodeActionError {
    match error {
        WorkspaceEditError::Malformed { message } => CodeActionError::Malformed { message },
        WorkspaceEditError::UnsupportedOperation { .. } => CodeActionError::Unsupported {
            message: error.to_string(),
        },
    }
}

/// Classify a resolved action. Only a `WorkspaceEdit` is representable by the
/// review; `Command` actions and unsupported kinds are declined with a typed
/// error.
pub fn classify_resolved_action(value: &Value) -> Result<ResolvedCodeAction, CodeActionError> {
    let object = value.as_object().ok_or_else(|| CodeActionError::Malformed {
        message: "Resolved code action must be an object".to_string(),
    })?;
    let title = object
        .get("title")
        .and_then(Value::as_str)
        .map(str::to_string);
    let kind = object
        .get("kind")
        .and_then(Value::as_str)
        .map(str::to_string);
    if object.get("disabled").is_some_and(|v| !v.is_null() && v != false) {
        return Err(CodeActionError::Unsupported {
            message: "This code action is disabled".into(),
        });
    }
    if let Some(command) = object.get("command").filter(|v| !v.is_null()) {
        let name = command.as_str().or_else(|| command["command"].as_str()).unwrap_or("unknown");
        return Err(CodeActionError::Unsupported {
            message: format!("Command '{name}' requires operations the review cannot represent"),
        });
    }
    if let Some(edit) = object.get("edit").filter(|edit| !edit.is_null()) {
        let edits = parse_workspace_edit(edit).map_err(map_workspace_edit_error)?;
        return Ok(ResolvedCodeAction { title, kind, edits });
    }
    if let Some(kind) = kind {
        return Err(CodeActionError::Unsupported {
            message: format!(
                "Code action kind '{kind}' operations the review cannot represent"
            ),
        });
    }
    Err(CodeActionError::Malformed {
        message: "Resolved code action has neither a workspace edit nor a command".to_string(),
    })
}

/// Convert a resolved action's workspace edit into a validated proposal with
/// before/after text for every affected document.
pub fn proposal_from_resolved_action<S: DocumentSnapshots + ?Sized>(
    value: &Value,
    snapshots: &S,
) -> Result<EditProposal, CodeActionError> {
    let resolved = classify_resolved_action(value)?;
    build_proposal(&resolved.edits, snapshots).map_err(CodeActionError::Validation)
}

/// Re-check every affected document version against the current synced state
/// before applying a reviewed proposal.
pub fn revalidate_code_action_proposal<S: DocumentSnapshots + ?Sized>(
    proposal: &EditProposal,
    snapshots: &S,
) -> Result<(), CodeActionError> {
    proposal
        .revalidate(snapshots)
        .map_err(CodeActionError::Validation)
}
