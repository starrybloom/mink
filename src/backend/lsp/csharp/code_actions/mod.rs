//! Quick actions at the caret (milestone 14, #80–#81).

mod cache;
mod error;
mod params;
mod request;
mod types;

pub use cache::CodeActionCache;
pub use error::CodeActionError;
pub use params::{
    caret_code_action_params, code_action_params, code_action_resolve_params, diagnostics_at_caret,
};
pub use request::request_code_actions;
pub use types::{
    CodeActionItem, CodeActionKey, CodeActionList, filter_actions, parse_code_actions,
};
