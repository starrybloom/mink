//! Multi-document edit proposal models.

pub use crate::csharp::completion::TextEdit;

/// One document's proposed edits with its revision binding. `version` is
/// `None` when the server omitted it (legacy `changes` or a null
/// `VersionedTextDocumentIdentifier`); validation binds it to the currently
/// synced revision.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct RawDocumentEdit {
    pub uri: String,
    pub version: Option<i64>,
    pub edits: Vec<TextEdit>,
}

impl RawDocumentEdit {
    pub fn new(uri: impl Into<String>, version: Option<i64>, edits: Vec<TextEdit>) -> Self {
        Self {
            uri: uri.into(),
            version,
            edits,
        }
    }
}

/// One document's validated proposal, bound to a specific synced revision with
/// exact before/after text for side-by-side review and per-document undo.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct DocumentProposal {
    pub uri: String,
    pub version: i64,
    pub edits: Vec<TextEdit>,
    pub before: String,
    pub after: String,
}

/// A complete multi-document proposal. Every destination and range has been
/// validated before the proposal exists.
#[derive(Debug, Clone, PartialEq, Eq, Default)]
pub struct EditProposal {
    pub documents: Vec<DocumentProposal>,
}
