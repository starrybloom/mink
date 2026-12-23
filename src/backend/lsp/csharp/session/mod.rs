//! Language session state: open-document versions, bounded pending requests,
//! deadlines, cancellation, generations, text sync, and restart replay.
//!
//! The session is protocol state independent of process I/O: production feeds
//! it every frame from the Roslyn transport, while tests feed scripted fake
//! server frames with explicit `Instant` values.

mod document;
mod request;
#[allow(clippy::module_inception)]
mod session;

pub use document::{OpenDocument, TextSync, replay_open_buffers};
pub(crate) use request::await_reply_with_progress;
pub use request::{
    REPLY_GRACE, REQUEST_DISCONNECTED_ERROR, REQUEST_TIMEOUT_ERROR, RequestSpec, await_reply,
    cancel_request_message, result_is_stale,
};
pub(crate) use session::is_csharp_path;
pub use session::{
    DID_CHANGE_DEBOUNCE, DID_CHANGE_MAX_DELAY, LanguageSession, PullAnswer, PullPublish,
    SessionNotification,
};
