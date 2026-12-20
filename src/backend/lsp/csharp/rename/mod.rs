//! Symbol rename across a solution (milestone 14, #82).

mod error;
mod identifier;
mod params;
mod proposal;
mod request;
mod types;

pub use error::RenameError;
pub use identifier::validate_new_name;
pub use params::{prepare_rename_params, rename_params};
pub use proposal::{revalidate_rename_proposal, workspace_edit_proposal};
pub use request::{
    LSP_METHOD_PREPARE_RENAME, LSP_METHOD_RENAME, rename_symbol, request_prepare_rename,
    request_rename,
};
pub use types::{PrepareRename, parse_prepare_rename};
