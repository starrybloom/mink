//! Typed errors for symbol rename preparation, validation, and proposals.

use std::fmt;

use crate::csharp::edits::{ProposalError, WorkspaceEditError};
use crate::csharp::service::LspError;

/// Failure while preparing, requesting, or validating a symbol rename.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum RenameError {
    /// The proposed new name is not a valid C# identifier.
    InvalidIdentifier { name: String, reason: String },
    /// The proposed new name is a reserved C# keyword.
    ReservedKeyword { name: String },
    /// No renameable symbol was identified at the position.
    UnresolvedSymbol { message: String },
    /// The `prepareRename` payload could not be parsed.
    MalformedPrepareRename { message: String },
    /// The rename `WorkspaceEdit` payload is malformed.
    MalformedWorkspaceEdit { message: String },
    /// The rename requires resource operations the review cannot represent.
    UnsupportedWorkspaceEdit { message: String },
    /// The rename workspace edit failed proposal validation.
    Validation(ProposalError),
    /// The language request failed, timed out, or was cancelled/stale.
    RequestFailed { message: String },
}

impl fmt::Display for RenameError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Self::InvalidIdentifier { name, reason } => {
                write!(f, "Invalid C# identifier '{name}': {reason}")
            }
            Self::ReservedKeyword { name } => {
                write!(f, "'{name}' is a reserved C# keyword")
            }
            Self::UnresolvedSymbol { message }
            | Self::MalformedPrepareRename { message }
            | Self::MalformedWorkspaceEdit { message }
            | Self::UnsupportedWorkspaceEdit { message }
            | Self::RequestFailed { message } => f.write_str(message),
            Self::Validation(error) => write!(f, "{error}"),
        }
    }
}

impl std::error::Error for RenameError {}

impl From<ProposalError> for RenameError {
    fn from(error: ProposalError) -> Self {
        Self::Validation(error)
    }
}

impl From<WorkspaceEditError> for RenameError {
    fn from(error: WorkspaceEditError) -> Self {
        match error {
            WorkspaceEditError::Malformed { message } => Self::MalformedWorkspaceEdit { message },
            WorkspaceEditError::UnsupportedOperation { .. } => Self::UnsupportedWorkspaceEdit {
                message: error.to_string(),
            },
        }
    }
}

impl From<RenameError> for LspError {
    fn from(error: RenameError) -> Self {
        Self::RequestFailed {
            message: error.to_string(),
        }
    }
}
