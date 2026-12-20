//! Synchronous typed code action requests.

use std::path::Path;
use std::time::Duration;

use serde_json::Value;

use super::error::CodeActionError;
use super::params::{caret_code_action_params, code_action_resolve_params};
use super::resolve::proposal_from_resolved_action;
use super::types::{CodeActionList, parse_code_actions};
use crate::csharp::capabilities::{LSP_METHOD_CODE_ACTION, LSP_METHOD_CODE_ACTION_RESOLVE};
use crate::csharp::edits::{DocumentSnapshots, EditProposal};
use crate::csharp::process::RoslynHandle;
use crate::csharp::requests::{Diagnostic, Position, TypedRequest, file_uri};

/// Discover code actions at `position`. Only stored diagnostics intersecting
/// the caret are sent in `context.diagnostics`. Requests share one
/// per-document group so a caret move or typing supersedes an older request.
pub fn request_code_actions(
    handle: &RoslynHandle,
    path: &Path,
    text: &str,
    version: i64,
    position: Position,
    stored_diagnostics: &[Diagnostic],
    timeout: Duration,
) -> Result<CodeActionList, String> {
    let params = caret_code_action_params(&file_uri(path), position, stored_diagnostics);
    let request = TypedRequest::new(path, text, version, LSP_METHOD_CODE_ACTION, params)
        .with_timeout(timeout)
        .with_cancel_key(format!("code_actions|{}", path.to_string_lossy()))
        .with_supersede(true);
    let value = handle.request(request)?;
    Ok(parse_code_actions(&value, path, version, position))
}

/// Fully resolve the selected action payload (`codeAction/resolve`). The
/// action payload comes from [`CodeActionItem::resolve_payload`].
pub fn request_resolved_code_action(
    handle: &RoslynHandle,
    path: &Path,
    text: &str,
    version: i64,
    action: &Value,
    timeout: Duration,
) -> Result<Value, String> {
    if !action["edit"].is_null() || !action["command"].is_null() || !action["disabled"].is_null() {
        return Ok(action.clone());
    }
    let params = code_action_resolve_params(action);
    let request = TypedRequest::new(path, text, version, LSP_METHOD_CODE_ACTION_RESOLVE, params)
        .with_timeout(timeout)
        .with_cancel_key(format!("code_action_resolve|{}", path.to_string_lossy()))
        .with_supersede(true);
    handle.request(request)
}

/// Resolve the selected action and convert its workspace edit into the
/// validated #79 proposal model. Commands and unsupported operations are
/// declined with a typed error.
pub fn resolve_code_action_proposal<S: DocumentSnapshots + ?Sized>(
    handle: &RoslynHandle,
    path: &Path,
    text: &str,
    version: i64,
    action: &Value,
    timeout: Duration,
    snapshots: &S,
) -> Result<EditProposal, CodeActionError> {
    let resolved = request_resolved_code_action(handle, path, text, version, action, timeout)
        .map_err(|message| CodeActionError::RequestFailed { message })?;
    proposal_from_resolved_action(&resolved, snapshots)
}
