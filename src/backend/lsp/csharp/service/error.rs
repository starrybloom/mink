//! Errors surfaced across the UniFFI boundary by the C# language service.

use std::fmt;

/// Failure from the C# language service.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Error)]
pub enum LspError {
    /// The Roslyn worker or transport could not be started.
    Unavailable { message: String },
    /// The requested document has not been synced to this session.
    InvalidDocument { message: String },
    /// The language request failed, timed out, or was cancelled/stale.
    RequestFailed { message: String },
}

impl fmt::Display for LspError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Self::Unavailable { message }
            | Self::InvalidDocument { message }
            | Self::RequestFailed { message } => f.write_str(message),
        }
    }
}

impl std::error::Error for LspError {}
