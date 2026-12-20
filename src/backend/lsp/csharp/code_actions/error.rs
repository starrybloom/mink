//! Typed errors for code action discovery, resolution, and review proposals.

use std::fmt;

use crate::csharp::edits::ProposalError;
use crate::csharp::service::LspError;

/// Failure while resolving or converting a selected code action.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum CodeActionError {
    /// The language request failed, timed out, or was cancelled/stale.
    RequestFailed { message: String },
    /// The action or its workspace edit payload is malformed.
    Malformed { message: String },
    /// The resolved action uses operations the review cannot represent
    /// (commands, file resource operations, or unsupported action kinds).
    Unsupported { message: String },
    /// The resolved workspace edit failed proposal validation.
    Validation(ProposalError),
}

impl fmt::Display for CodeActionError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Self::RequestFailed { message } | Self::Malformed { message } => f.write_str(message),
            Self::Unsupported { message } => f.write_str(message),
            Self::Validation(error) => write!(f, "{error}"),
        }
    }
}

impl std::error::Error for CodeActionError {}

impl From<ProposalError> for CodeActionError {
    fn from(error: ProposalError) -> Self {
        Self::Validation(error)
    }
}

impl From<CodeActionError> for LspError {
    fn from(error: CodeActionError) -> Self {
        Self::RequestFailed {
            message: error.to_string(),
        }
    }
}
