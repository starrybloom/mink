//! Formatting result and typed failures.

use std::fmt;

use crate::csharp::completion::TextEdit;
use crate::csharp::service::LspError;

/// Result of formatting one synced document snapshot.
///
/// Backend-only for now: the UniFFI export is added in the UI phase when the
/// formatting screens exist.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct FormatResult {
    /// Minimal line-based edits that rewrite the formatted snapshot into the
    /// formatter output. Applying the whole list is one undoable edit.
    pub edits: Vec<TextEdit>,
    /// Whether the formatter output differs from the input. Already-formatted
    /// input reports `false` with no edits so document history stays unchanged.
    pub changed: bool,
}

/// Typed failures from on-demand formatting, each carrying an explanatory
/// message for the caller.
///
/// Backend-only for now: the UniFFI export is added in the UI phase.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum FormatError {
    /// No CSharpier launcher (or `dotnet`) could be located.
    MissingFormatter { message: String },
    /// The formatter process could not be started.
    SpawnFailed { message: String },
    /// The formatter did not finish within the deadline and was killed.
    Timeout { message: String, timeout_ms: u64 },
    /// CSharpier exited non-zero; its captured stderr is included.
    FormatterFailed {
        message: String,
        exit_code: Option<i32>,
        stderr: String,
    },
    /// CSharpier succeeded but wrote output that is not UTF-8 C# text.
    InvalidOutput { message: String },
    /// CSharpier wrote more than the output cap; nothing was buffered.
    OutputTooLarge { message: String, limit: usize },
    /// The document changed or closed while CSharpier was running.
    StaleDocument { message: String },
}

impl fmt::Display for FormatError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Self::MissingFormatter { message }
            | Self::SpawnFailed { message }
            | Self::Timeout { message, .. }
            | Self::FormatterFailed { message, .. }
            | Self::InvalidOutput { message }
            | Self::OutputTooLarge { message, .. }
            | Self::StaleDocument { message } => f.write_str(message),
        }
    }
}

impl std::error::Error for FormatError {}

impl From<FormatError> for LspError {
    fn from(error: FormatError) -> Self {
        match error {
            FormatError::MissingFormatter { message } | FormatError::SpawnFailed { message } => {
                Self::Unavailable { message }
            }
            FormatError::Timeout { message, .. }
            | FormatError::FormatterFailed { message, .. }
            | FormatError::InvalidOutput { message }
            | FormatError::OutputTooLarge { message, .. }
            | FormatError::StaleDocument { message } => Self::RequestFailed { message },
        }
    }
}
