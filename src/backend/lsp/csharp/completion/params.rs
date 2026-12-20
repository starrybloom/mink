//! `textDocument/completion` parameter builder.

use serde_json::{Value, json};

use crate::csharp::requests::Position;

#[derive(Clone, Copy, uniffi::Enum)]
pub enum CompletionReason {
    Automatic,
    MemberAccess,
    Explicit,
    Incomplete,
}

/// Parameters for `textDocument/completion` at a UTF-16 position.
pub fn completion_params(uri: &str, position: Position, reason: CompletionReason) -> Value {
    let context = match reason {
        CompletionReason::MemberAccess => json!({"triggerKind": 2, "triggerCharacter": "."}),
        CompletionReason::Incomplete => json!({"triggerKind": 3}),
        // LSP Invoked covers explicit requests and ordinary identifier typing.
        CompletionReason::Automatic | CompletionReason::Explicit => json!({"triggerKind": 1}),
    };
    json!({
        "textDocument": { "uri": uri },
        "position": { "line": position.line, "character": position.character },
        "context": context
    })
}
