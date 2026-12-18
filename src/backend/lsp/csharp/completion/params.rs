//! `textDocument/completion` parameter builder.

use serde_json::{Value, json};

use crate::csharp::requests::Position;

/// Parameters for `textDocument/completion` at a UTF-16 position.
pub fn completion_params(uri: &str, position: Position) -> Value {
    json!({
        "textDocument": { "uri": uri },
        "position": { "line": position.line, "character": position.character },
        "context": { "triggerKind": 1 }
    })
}
