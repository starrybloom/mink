//! Synchronous typed completion request.

use std::path::Path;
use std::time::Duration;

use super::params::completion_params;
use super::types::{CompletionResult, parse_completion};
use crate::csharp::capabilities::LSP_METHOD_COMPLETION;
use crate::csharp::process::RoslynHandle;
use crate::csharp::requests::{Position, TypedRequest, file_uri};

/// Request completions at `position` and parse the server result. Requests
/// share one per-document group, so typing supersedes an older completion.
pub fn request_completion(
    handle: &RoslynHandle,
    path: &Path,
    text: &str,
    version: i64,
    position: Position,
    timeout: Duration,
) -> Result<CompletionResult, String> {
    let params = completion_params(&file_uri(path), position);
    let request = TypedRequest::new(path, text, version, LSP_METHOD_COMPLETION, params)
        .with_timeout(timeout)
        .with_cancel_key(format!("completion|{}", path.to_string_lossy()))
        .with_supersede(true);
    let value = handle.request(request)?;
    Ok(parse_completion(&value, text, position))
}
