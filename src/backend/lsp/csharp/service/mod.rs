//! UniFFI-facing C# language service session.
//!
//! Swift owns a [`CSharpSession`] for an open workspace, syncs document
//! buffers with monotonically increasing versions, and awaits typed completion
//! or hover results without blocking its main actor.

mod error;
mod session;
mod types;

pub use error::LspError;
pub use session::{CSharpSession, accepted_sync_version};
pub use types::{HoverResult, QuickAction, ReviewChange};
