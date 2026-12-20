//! Request/notification parameter builders and UTF-8/UTF-16 position helpers.
//!
//! LSP positions are UTF-16 code units (`line`, `character`); every helper
//! here converts at character boundaries so astral surrogate pairs and
//! multi-byte scalar values are never split.

mod params;
mod position;
mod typed;
mod types;
mod uri;

pub use params::{
    did_change_incremental_params, did_change_params, did_close_params, did_open_params,
    initialize_params, project_open_params, references_params, solution_open_params,
};
pub(crate) use position::logical_lines;
pub use position::{byte_to_utf16, compute_incremental_change, position, utf16_to_byte};
pub use typed::TypedRequest;
pub use types::{Diagnostic, Position, Range};
pub use uri::{file_uri, uri_path};
