//! Synchronous typed code action requests.

use std::path::Path;
use std::time::Duration;

use super::params::caret_code_action_params;
use super::types::{CodeActionList, parse_code_actions};
use crate::csharp::capabilities::LSP_METHOD_CODE_ACTION;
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
