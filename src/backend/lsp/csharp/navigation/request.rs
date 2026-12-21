//! Navigation parameters, capability checks, origin symbol extraction, and
//! shared request-error classification.

use std::path::Path;

use serde_json::{Value, json};

use super::types::{NavigationOperation, NavigationStatus, OriginSymbol};
use crate::csharp::capabilities::{
    LSP_METHOD_DEFINITION, LSP_METHOD_IMPLEMENTATION, LSP_METHOD_TYPE_DEFINITION,
    LanguageCapabilities,
};
use crate::csharp::edits::LineIndex;
use crate::csharp::requests::{Position, Range, file_uri, position as utf16_position};

/// Parameters shared by definition, implementation, and type definition.
pub fn navigation_params(uri: &str, position: Position) -> Value {
    json!({
        "textDocument": { "uri": uri },
        "position": { "line": position.line, "character": position.character }
    })
}

pub fn method_for(operation: NavigationOperation) -> &'static str {
    match operation {
        NavigationOperation::Definition => LSP_METHOD_DEFINITION,
        NavigationOperation::Implementation => LSP_METHOD_IMPLEMENTATION,
        NavigationOperation::TypeDefinition => LSP_METHOD_TYPE_DEFINITION,
    }
}

/// True when the negotiated server capabilities allow the lookup. Unknown
/// capabilities (not yet initialized) do not block the request; the server
/// answer or transport error decides then.
pub fn supports_operation(
    capabilities: Option<&LanguageCapabilities>,
    operation: NavigationOperation,
) -> bool {
    let Some(capabilities) = capabilities else {
        return true;
    };
    match operation {
        NavigationOperation::Definition => capabilities.supports_definition(),
        NavigationOperation::Implementation => capabilities.supports_implementation(),
        NavigationOperation::TypeDefinition => capabilities.supports_type_definition(),
    }
}

pub fn unsupported_message(operation: NavigationOperation) -> String {
    match operation {
        NavigationOperation::Definition => {
            "Go to definition is not supported by the C# language server".to_string()
        }
        NavigationOperation::Implementation => {
            "Find implementations is not supported by the C# language server".to_string()
        }
        NavigationOperation::TypeDefinition => {
            "Go to type definition is not supported by the C# language server".to_string()
        }
    }
}

pub fn not_found_message(
    operation: NavigationOperation,
    symbol: &str,
    position: Position,
) -> String {
    let target = if symbol.is_empty() {
        format!("line {}, column {}", position.line, position.character)
    } else {
        format!("'{symbol}'")
    };
    match operation {
        NavigationOperation::Definition => format!("No definition found for {target}"),
        NavigationOperation::Implementation => format!("No implementations found for {target}"),
        NavigationOperation::TypeDefinition => {
            format!("No type destination is available for {target}")
        }
    }
}

impl NavigationOperation {
    pub fn status_for_empty(self) -> NavigationStatus {
        NavigationStatus::NotFound
    }
}

fn is_identifier_part(ch: char) -> bool {
    ch == '_' || ch.is_alphanumeric()
}

/// Identifier token at (or immediately before) a UTF-16 caret position, plus
/// its exact UTF-16 range. When no identifier is present the range is
/// zero-width at the caret.
pub fn identifier_at(text: &str, position: Position) -> (String, Range) {
    let empty = Range::new(position, position);
    let Ok(mut start) = LineIndex::new(text).resolve(position) else {
        return (String::new(), empty);
    };
    let mut end = start;
    while let Some(ch) = text[..start].chars().next_back() {
        if !is_identifier_part(ch) {
            break;
        }
        start -= ch.len_utf8();
    }
    while let Some(ch) = text[end..].chars().next() {
        if !is_identifier_part(ch) {
            break;
        }
        end += ch.len_utf8();
    }
    if start == end {
        return (String::new(), empty);
    }
    (
        text[start..end].to_string(),
        Range::new(utf16_position(text, start), utf16_position(text, end)),
    )
}

pub fn origin_from(path: &Path, text: &str, version: i64, position: Position) -> OriginSymbol {
    let (name, range) = identifier_at(text, position);
    OriginSymbol {
        name,
        path: path.to_string_lossy().into_owned(),
        uri: file_uri(path),
        position,
        range,
        document_version: version,
    }
}

/// How a per-count request failure should be reflected in a usage count.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum RequestErrorKind {
    /// Still calculable: timeout, cancellation, or supersession.
    Pending,
    /// Document/revision moved underneath the request.
    Stale,
    /// Transport/capability/queue failure that should surface as an error.
    Failed,
}

pub fn classify_request_error(message: &str) -> RequestErrorKind {
    let lower = message.to_ascii_lowercase();
    if lower.contains("stale")
        || lower.contains("document closed")
        || lower.contains("document changed before")
        || lower.contains("text changed without")
        || lower.contains("document changed while")
    {
        return RequestErrorKind::Stale;
    }
    if lower.contains("timed out")
        || lower.contains("cancelled")
        || lower.contains("superseded")
        || lower.contains("generation changed")
    {
        return RequestErrorKind::Pending;
    }
    RequestErrorKind::Failed
}
