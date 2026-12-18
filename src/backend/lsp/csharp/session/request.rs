//! Request specifications, pending-request state, and staleness checks.

use std::path::PathBuf;
use std::sync::mpsc;
use std::time::{Duration, Instant};

use serde_json::{Value, json};

use crate::csharp::capabilities::LSP_METHOD_CANCEL_REQUEST;
use crate::csharp::protocol::Message;

#[derive(Debug, Clone)]
pub struct RequestSpec {
    pub path: PathBuf,
    pub text: String,
    pub version: i64,
    pub method: String,
    pub params: Value,
    pub timeout: Duration,
    /// Requests sharing this key belong to one interactive workflow. `None`
    /// uses `method + document`, which is the normal request default.
    pub cancel_key: Option<String>,
    /// True for the request that starts/replaces a workflow. Sibling resolves
    /// set false so they can run in parallel under the same key.
    pub supersede: bool,
    pub reply: mpsc::Sender<Result<Value, String>>,
}

#[derive(Debug)]
pub(super) struct PendingRequest {
    pub(super) generation: u64,
    pub(super) method: String,
    pub(super) cancel_key: String,
    pub(super) path: Option<PathBuf>,
    pub(super) version: Option<i64>,
    pub(super) deadline: Instant,
    pub(super) reply: mpsc::Sender<Result<Value, String>>,
}

/// A server result is stale when the document has advanced past the version it
/// was produced for, or the server generation no longer matches the active one.
pub fn result_is_stale(
    result_version: Option<i64>,
    current_version: i64,
    result_generation: u64,
    active_generation: u64,
) -> bool {
    result_generation != active_generation || result_version.is_some_and(|v| v < current_version)
}

pub fn cancel_request_message(id: i64) -> Message {
    Message::Notification {
        method: LSP_METHOD_CANCEL_REQUEST.to_string(),
        params: json!({ "id": id }),
    }
}
