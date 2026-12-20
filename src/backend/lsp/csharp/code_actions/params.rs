//! `textDocument/codeAction` and `codeAction/resolve` parameter builders.

use serde_json::{Value, json};

use crate::csharp::requests::{Diagnostic, Position, Range};

fn position_in_range(position: Position, range: Range) -> bool {
    let point = (position.line, position.character);
    let start = (range.start.line, range.start.character);
    let end = (range.end.line, range.end.character);
    start <= point && point <= end
}

/// Diagnostics from the stored report that intersect the caret. Boundary
/// positions (start and end) count as intersecting.
pub fn diagnostics_at_caret(diagnostics: &[Diagnostic], caret: Position) -> Vec<Diagnostic> {
    diagnostics
        .iter()
        .filter(|diagnostic| position_in_range(caret, diagnostic.range))
        .cloned()
        .collect()
}

/// Parameters for `textDocument/codeAction` covering `range` and the given
/// diagnostics. The input diagnostics are serialized as-is; use
/// [`caret_code_action_params`] to filter stored diagnostics to the caret.
pub fn code_action_params(uri: &str, range: Range, diagnostics: &[Diagnostic]) -> Value {
    json!({
        "textDocument": { "uri": uri },
        "range": {
            "start": { "line": range.start.line, "character": range.start.character },
            "end": { "line": range.end.line, "character": range.end.character }
        },
        "context": { "diagnostics": diagnostics }
    })
}

/// Parameters for a caret request: a zero-width caret range plus only the
/// stored diagnostics that intersect that caret.
pub fn caret_code_action_params(
    uri: &str,
    caret: Position,
    stored_diagnostics: &[Diagnostic],
) -> Value {
    let relevant = diagnostics_at_caret(stored_diagnostics, caret);
    code_action_params(uri, Range::new(caret, caret), &relevant)
}

/// Parameters for `codeAction/resolve`: the selected code action itself.
pub fn code_action_resolve_params(action: &Value) -> Value {
    action.clone()
}
