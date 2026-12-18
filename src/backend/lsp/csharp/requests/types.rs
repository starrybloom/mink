//! LSP position, range, and diagnostic types.

use serde::{Deserialize, Serialize};
use serde_json::Value;

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize, uniffi::Record)]
pub struct Position {
    pub line: u32,
    pub character: u32,
}

impl Position {
    pub const fn new(line: u32, character: u32) -> Self {
        Self { line, character }
    }

    /// Parse an LSP `{line, character}` object without cloning the payload.
    pub fn from_json(value: &Value) -> Option<Self> {
        let line = value
            .get("line")?
            .as_u64()
            .and_then(|line| u32::try_from(line).ok())?;
        let character = value
            .get("character")?
            .as_u64()
            .and_then(|character| u32::try_from(character).ok())?;
        Some(Self { line, character })
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize, uniffi::Record)]
#[uniffi(name = "LspRange")]
pub struct Range {
    pub start: Position,
    pub end: Position,
}

impl Range {
    pub const fn new(start: Position, end: Position) -> Self {
        Self { start, end }
    }

    /// Parse an LSP `{start, end}` range object without cloning the payload.
    pub fn from_json(value: &Value) -> Option<Self> {
        let start = Position::from_json(value.get("start")?)?;
        let end = Position::from_json(value.get("end")?)?;
        Some(Self { start, end })
    }
}

/// One LSP diagnostic, decoded from the JSON payload while keeping unknown
/// server fields out of the lean engine.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct Diagnostic {
    pub range: Range,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub severity: Option<u32>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub code: Option<Value>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub source: Option<String>,
    pub message: String,
    #[serde(
        default,
        rename = "relatedInformation",
        skip_serializing_if = "Option::is_none"
    )]
    pub related_information: Option<Value>,
}
