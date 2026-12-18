//! Lean Quick Info model and Roslyn hover response parsing.

use serde::{Deserialize, Serialize};
use serde_json::Value;

use crate::csharp::requests::Range;

/// Symbol information for the hovered range. `contents` is the markdown or
/// plain text supplied by the server.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct Hover {
    pub contents: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub range: Option<Range>,
}

fn contents_piece(value: &Value) -> Option<String> {
    match value {
        Value::String(text) => Some(text.clone()),
        Value::Object(object) => object
            .get("value")
            .and_then(Value::as_str)
            .map(str::to_string),
        _ => None,
    }
}

fn parse_contents(value: &Value) -> Option<String> {
    match value {
        Value::Array(items) => {
            let pieces: Vec<String> = items
                .iter()
                .filter_map(contents_piece)
                .filter(|piece| !piece.trim().is_empty())
                .collect();
            (!pieces.is_empty()).then(|| pieces.join("\n\n"))
        }
        other => contents_piece(other),
    }
}

/// Parse a `textDocument/hover` result. Null and empty responses return
/// `None` so a delayed or empty answer never covers a different symbol.
pub fn parse_hover(value: &Value) -> Option<Hover> {
    let object = value.as_object()?;
    let contents = parse_contents(object.get("contents")?)?;
    if contents.trim().is_empty() {
        return None;
    }
    let range = object.get("range").and_then(Range::from_json);
    Some(Hover { contents, range })
}
