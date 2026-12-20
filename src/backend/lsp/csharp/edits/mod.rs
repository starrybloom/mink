//! Multi-document edit proposals (milestone 14, #79).
//!
//! A proposed change is modeled as text edits grouped by document URI, each
//! group bound to a synced revision. Validation checks every destination,
//! UTF-16 range, overlap, and version before a proposal exists; any failure
//! rejects the whole proposal. Applying edits to buffers stays in the UI phase.

mod error;
mod position;
mod proposal;
mod snapshot;
mod types;
mod workspace_edit;

pub use error::{ProposalError, RangeBoundsError, WorkspaceEditError};
pub(crate) use position::LineIndex;
pub use proposal::build_proposal;
pub use snapshot::{DocumentSnapshots, SnapshotMap, SyncedDocument};
pub use types::{DocumentProposal, EditProposal, RawDocumentEdit, TextEdit};
pub use workspace_edit::parse_workspace_edit;
