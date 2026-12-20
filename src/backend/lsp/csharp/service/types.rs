//! Lean UniFFI hover result record.

use crate::csharp::hover::Hover;
use crate::csharp::requests::Range;

/// Quick Info returned to Swift. An empty `contents` means the server had no
/// information at the requested position and the popup should stay hidden.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct HoverResult {
    pub contents: String,
    pub range: Option<Range>,
}

impl From<Option<Hover>> for HoverResult {
    fn from(hover: Option<Hover>) -> Self {
        match hover {
            Some(hover) => Self {
                contents: hover.contents,
                range: hover.range,
            },
            None => Self {
                contents: String::new(),
                range: None,
            },
        }
    }
}

/// One enabled quick action offered at the caret. `payload` is the full
/// resolve payload to pass back to [`super::CSharpSession::review_action`];
/// `description` carries the action kind (`quickfix`, `refactor`, ...).
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct QuickAction {
    pub title: String,
    pub description: String,
    pub payload: String,
}

/// One document's proposed change bound to its synced revision, with exact
/// before/after text for review and per-document undo.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct ReviewChange {
    pub uri: String,
    pub version: i64,
    pub before: String,
    pub after: String,
}
