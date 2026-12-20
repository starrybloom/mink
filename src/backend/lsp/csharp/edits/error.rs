//! Typed validation and parsing errors for edit proposals.

use std::fmt;

use crate::csharp::requests::Range;
use crate::csharp::service::LspError;

/// Why a UTF-16 position cannot be resolved against buffer text.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum RangeBoundsError {
    /// The line index is past the last logical line of the document.
    LineOutOfBounds { line: u32, line_count: usize },
    /// The UTF-16 column is past the end of the line.
    CharacterOutOfBounds {
        line: u32,
        character: u32,
        line_length: u32,
    },
    /// The UTF-16 column lands inside an astral character's surrogate pair.
    SplitsSurrogatePair { line: u32, character: u32 },
}

impl fmt::Display for RangeBoundsError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Self::LineOutOfBounds { line, line_count } => write!(
                f,
                "line {line} is out of bounds for {line_count} logical lines"
            ),
            Self::CharacterOutOfBounds {
                line,
                character,
                line_length,
            } => write!(
                f,
                "character {character} is out of bounds for line {line} ({line_length} UTF-16 units)"
            ),
            Self::SplitsSurrogatePair { line, character } => write!(
                f,
                "character {character} on line {line} splits a surrogate pair"
            ),
        }
    }
}

/// Failure that rejects a whole multi-document edit proposal. No document is
/// partially applied when any variant is returned.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum ProposalError {
    /// A destination document is not open/synced, so its buffer is unknown.
    DocumentNotSynced { uri: String },
    /// An explicit edit version differs from the currently synced version.
    VersionMismatch {
        uri: String,
        proposed: i64,
        current: i64,
    },
    /// Two grouped edits for the same document were bound to different versions.
    ConflictingVersion {
        uri: String,
        first: i64,
        second: i64,
    },
    /// A range's start sorts after its end.
    InvertedRange {
        uri: String,
        edit_index: usize,
        range: Range,
    },
    /// A range position is outside the snapshot text.
    RangeOutOfBounds {
        uri: String,
        edit_index: usize,
        range: Range,
        cause: RangeBoundsError,
    },
    /// Two edits in the same document touch the same text.
    OverlappingEdits {
        uri: String,
        first_edit: usize,
        second_edit: usize,
    },
    /// A document's text changed during review at the same version.
    ContentChanged { uri: String, version: i64 },
}

impl fmt::Display for ProposalError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Self::DocumentNotSynced { uri } => {
                write!(f, "Document {uri} is not synced for review")
            }
            Self::VersionMismatch {
                uri,
                proposed,
                current,
            } => write!(
                f,
                "Proposed edit for {uri} targets version {proposed}, but the synced version is {current}"
            ),
            Self::ConflictingVersion { uri, first, second } => write!(
                f,
                "Conflicting proposed versions {first} and {second} for {uri}"
            ),
            Self::InvertedRange {
                uri,
                edit_index,
                range,
            } => write!(
                f,
                "Edit {edit_index} in {uri} has an inverted range ({}:{}..{}:{})",
                range.start.line,
                range.start.character,
                range.end.line,
                range.end.character
            ),
            Self::RangeOutOfBounds {
                uri,
                edit_index,
                range,
                cause,
            } => write!(
                f,
                "Edit {edit_index} in {uri} has an out-of-bounds range ({}:{}..{}:{}): {cause}",
                range.start.line,
                range.start.character,
                range.end.line,
                range.end.character
            ),
            Self::OverlappingEdits {
                uri,
                first_edit,
                second_edit,
            } => write!(
                f,
                "Edits {first_edit} and {second_edit} in {uri} overlap"
            ),
            Self::ContentChanged { uri, version } => write!(
                f,
                "Document {uri} content changed at version {version} during review"
            ),
        }
    }
}

impl std::error::Error for ProposalError {}

impl From<ProposalError> for LspError {
    fn from(error: ProposalError) -> Self {
        match error {
            ProposalError::DocumentNotSynced { uri } => Self::InvalidDocument {
                message: format!("Document {uri} is not open in the C# language service"),
            },
            other => Self::RequestFailed {
                message: other.to_string(),
            },
        }
    }
}

/// Why an LSP `WorkspaceEdit` could not be represented as a review proposal.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum WorkspaceEditError {
    /// The payload is not a well-formed `WorkspaceEdit`.
    Malformed { message: String },
    /// A resource operation (create/rename/delete) cannot be represented by the
    /// text-edit review.
    UnsupportedOperation { kind: String, uri: Option<String> },
}

impl fmt::Display for WorkspaceEditError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Self::Malformed { message } => f.write_str(message),
            Self::UnsupportedOperation { kind, uri } => match uri {
                Some(uri) => write!(
                    f,
                    "Workspace edit operation '{kind}' on {uri} is not supported; operations the review cannot represent"
                ),
                None => write!(
                    f,
                    "Workspace edit operation '{kind}' is not supported; operations the review cannot represent"
                ),
            },
        }
    }
}

impl std::error::Error for WorkspaceEditError {}
