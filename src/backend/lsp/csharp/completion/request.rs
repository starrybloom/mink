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
    let mut value = handle.request(request)?;
    // Roslyn can return thousands of unimported types. Only send prefix matches across FFI.
    let prefix = super::trailing_identifier_range(text, position);
    if prefix.start.character < position.character {
        let line = text
            .split('\n')
            .nth(position.line as usize)
            .unwrap_or_default();
        let start = crate::csharp::requests::utf16_to_byte(line, prefix.start.character as usize);
        let end = crate::csharp::requests::utf16_to_byte(line, position.character as usize);
        let typed = &line[start..end];
        let needle = typed.to_lowercase();
        if let Some(items) = value
            .get_mut("items")
            .and_then(serde_json::Value::as_array_mut)
        {
            items.retain(|item| {
                item["label"]
                    .as_str()
                    .is_some_and(|label| label.to_lowercase().starts_with(&needle))
            });
            // Keep local symbols ahead of imports, then favour short, case-matching names.
            if !line[..start].ends_with('.') && items.len() > 50 {
                items.sort_by_key(|item| {
                    let label = item["label"].as_str().unwrap_or_default();
                    (
                        !label.starts_with(typed),
                        item["labelDetails"]["description"].is_string(),
                        label.len(),
                    )
                });
            }
        }
    }
    Ok(parse_completion(&value, text, position))
}
