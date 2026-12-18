//! Synchronous typed hover request.

use std::path::Path;
use std::time::Duration;

use super::params::hover_params;
use super::types::{Hover, parse_hover};
use crate::csharp::capabilities::LSP_METHOD_HOVER;
use crate::csharp::process::RoslynHandle;
use crate::csharp::requests::{Position, TypedRequest, file_uri};

/// Request Quick Info at `position` and parse the server result. Requests
/// share one per-document group, so moving the pointer supersedes the previous
/// hover before its late reply can land.
pub fn request_hover(
    handle: &RoslynHandle,
    path: &Path,
    text: &str,
    version: i64,
    position: Position,
    timeout: Duration,
) -> Result<Option<Hover>, String> {
    let params = hover_params(&file_uri(path), position);
    let request = TypedRequest::new(path, text, version, LSP_METHOD_HOVER, params)
        .with_timeout(timeout)
        .with_cancel_key(format!("hover|{}", path.to_string_lossy()))
        .with_supersede(true);
    let value = handle.request(request)?;
    Ok(parse_hover(&value))
}
