//! `textDocument/hover` parameter builder.

use serde_json::{Value, json};

use crate::csharp::requests::Position;

/// Parameters for `textDocument/hover` at a UTF-16 position.
pub fn hover_params(uri: &str, position: Position) -> Value {
    json!({
        "textDocument": { "uri": uri },
        "position": { "line": position.line, "character": position.character }
    })
}
