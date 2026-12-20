//! Quick actions at the caret (milestone 14, #80–#81).

mod cache;
mod error;
mod params;
mod request;
mod resolve;
mod types;

pub use cache::CodeActionCache;
pub use error::CodeActionError;
pub(crate) use params::position_in_range;
pub use params::{
    caret_code_action_params, code_action_params, code_action_resolve_params, diagnostics_at_caret,
    diagnostics_fingerprint,
};
pub use request::{
    request_code_actions, request_resolved_code_action, resolve_code_action_proposal,
};
pub use resolve::{
    ResolvedCodeAction, classify_resolved_action, proposal_from_resolved_action,
    revalidate_code_action_proposal,
};
pub use types::{
    CodeActionItem, CodeActionKey, CodeActionList, filter_actions, parse_code_actions,
};
