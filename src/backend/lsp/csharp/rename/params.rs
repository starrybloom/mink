//! `textDocument/prepareRename` and `textDocument/rename` parameter builders.

use serde_json::{Value, json};

use crate::csharp::requests::Position;

/// Parameters for `textDocument/prepareRename` at a UTF-16 position.
pub fn prepare_rename_params(uri: &str, position: Position) -> Value {
    json!({
        "textDocument": { "uri": uri },
        "position": { "line": position.line, "character": position.character }
    })
}

/// Parameters for `textDocument/rename` at a UTF-16 position.
pub fn rename_params(uri: &str, position: Position, new_name: &str) -> Value {
    json!({
        "textDocument": { "uri": uri },
        "position": { "line": position.line, "character": position.character },
        "newName": new_name
    })
}
