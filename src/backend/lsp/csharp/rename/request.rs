//! Synchronous typed rename requests.

use std::path::Path;
use std::time::Duration;

use serde_json::Value;

use super::error::RenameError;
use super::identifier::validate_new_name;
use super::params::{prepare_rename_params, rename_params};
use super::proposal::workspace_edit_proposal;
use super::types::{PrepareRename, parse_prepare_rename};
use crate::csharp::edits::{DocumentSnapshots, EditProposal};
use crate::csharp::process::RoslynHandle;
use crate::csharp::requests::{Position, TypedRequest, file_uri};

pub const LSP_METHOD_PREPARE_RENAME: &str = "textDocument/prepareRename";
pub const LSP_METHOD_RENAME: &str = "textDocument/rename";

/// Prepare a rename at `position`. An unresolved symbol returns a typed
/// error so application is prevented before any edit is requested.
pub fn request_prepare_rename(
    handle: &RoslynHandle,
    path: &Path,
    text: &str,
    version: i64,
    position: Position,
    timeout: Duration,
) -> Result<PrepareRename, RenameError> {
    let params = prepare_rename_params(&file_uri(path), position);
    let request = TypedRequest::new(path, text, version, LSP_METHOD_PREPARE_RENAME, params)
        .with_timeout(timeout)
        .with_cancel_key(format!("prepare_rename|{}", path.to_string_lossy()))
        .with_supersede(true);
    let value = handle
        .request(request)
        .map_err(|message| RenameError::RequestFailed { message })?;
    parse_prepare_rename(&value)
}

/// Request a rename for `new_name`. The name is validated as a C# identifier
/// before any request is sent. The synced buffer `text`/`version` travels on
/// the request so Roslyn sees unsaved content. Returns the raw
/// `WorkspaceEdit` payload for conversion via [`workspace_edit_proposal`].
pub fn request_rename(
    handle: &RoslynHandle,
    path: &Path,
    text: &str,
    version: i64,
    position: Position,
    new_name: &str,
    timeout: Duration,
) -> Result<Value, RenameError> {
    validate_new_name(new_name)?;
    let params = rename_params(&file_uri(path), position, new_name);
    let request = TypedRequest::new(path, text, version, LSP_METHOD_RENAME, params)
        .with_timeout(timeout)
        .with_cancel_key(format!("rename|{}", path.to_string_lossy()))
        .with_supersede(true);
    handle
        .request(request)
        .map_err(|message| RenameError::RequestFailed { message })
}

/// Full rename flow: validate the new name, send `textDocument/rename` with
/// the synced buffer, then convert the returned `WorkspaceEdit` into a
/// validated proposal bound to every affected document revision.
#[allow(clippy::too_many_arguments)]
pub fn rename_symbol<S: DocumentSnapshots + ?Sized>(
    handle: &RoslynHandle,
    path: &Path,
    text: &str,
    version: i64,
    position: Position,
    new_name: &str,
    snapshots: &S,
    timeout: Duration,
) -> Result<EditProposal, RenameError> {
    let value = request_rename(handle, path, text, version, position, new_name, timeout)?;
    workspace_edit_proposal(&value, snapshots)
}
