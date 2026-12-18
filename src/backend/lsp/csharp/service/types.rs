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
