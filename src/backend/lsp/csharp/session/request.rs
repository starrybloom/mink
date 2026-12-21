//! Request specifications, pending-request state, and staleness checks.

use std::path::PathBuf;
use std::sync::mpsc::{self, RecvTimeoutError};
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
    pub(super) partial_token: Option<String>,
    pub(super) deferred_completion: Option<Box<Value>>,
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

/// Grace beyond the declared request deadline so the worker's own expiry
/// error wins the race before the caller gives up on the reply channel.
pub const REPLY_GRACE: Duration = Duration::from_millis(250);
/// Local timeout error returned when no reply arrives within
/// `timeout + REPLY_GRACE`.
pub const REQUEST_TIMEOUT_ERROR: &str = "C# language request timed out";
/// Error returned when the reply channel closes without a reply.
pub const REQUEST_DISCONNECTED_ERROR: &str = "C# language service disconnected";

/// Block until a correlated reply arrives, bounded by `timeout` plus the
/// worker grace. Superseded, cancelled, stale and timed-out requests arrive as
/// `Err` from the worker, so they surface here unchanged.
pub fn await_reply(
    reply: mpsc::Receiver<Result<Value, String>>,
    timeout: Duration,
) -> Result<Value, String> {
    await_reply_with_progress(reply, timeout, None)
}

pub(crate) fn await_reply_with_progress(
    reply: mpsc::Receiver<Result<Value, String>>,
    timeout: Duration,
    mut progress: Option<&mut dyn FnMut(&Value)>,
) -> Result<Value, String> {
    let start = Instant::now();
    let budget = timeout.saturating_add(REPLY_GRACE);
    loop {
        let value = match reply.recv_timeout(budget.saturating_sub(start.elapsed())) {
            Ok(result) => result?,
            Err(RecvTimeoutError::Timeout) => return Err(REQUEST_TIMEOUT_ERROR.into()),
            Err(RecvTimeoutError::Disconnected) => return Err(REQUEST_DISCONNECTED_ERROR.into()),
        };
        if let Some(callback) = &mut progress
            && value["partialReferences"].is_array()
        {
            callback(&value["partialReferences"]);
        } else {
            return Ok(value);
        }
    }
}
