//! Parse LSP `WorkspaceEdit` payloads (`documentChanges` and legacy `changes`)
//! into version-bound raw document edit groups.

use serde_json::Value;

use super::error::WorkspaceEditError;
use super::types::{RawDocumentEdit, TextEdit};
use crate::csharp::requests::Range;

fn malformed(message: impl Into<String>) -> WorkspaceEditError {
    WorkspaceEditError::Malformed {
        message: message.into(),
    }
}

fn parse_edits(value: Option<&Value>, uri: &str, group: usize) -> Result<Vec<TextEdit>, WorkspaceEditError> {
    let edits = value
        .and_then(Value::as_array)
        .ok_or_else(|| malformed(format!("Workspace edit for {uri} is missing an edits array")))?;
    let mut parsed = Vec::with_capacity(edits.len());
    for (index, edit) in edits.iter().enumerate() {
        let range = edit
            .get("range")
            .and_then(Range::from_json)
            .ok_or_else(|| {
                malformed(format!(
                    "Workspace edit {group} for {uri} has edit {index} without a valid range"
                ))
            })?;
        let new_text = edit
            .get("newText")
            .and_then(Value::as_str)
            .ok_or_else(|| {
                malformed(format!(
                    "Workspace edit {group} for {uri} has edit {index} without newText"
                ))
            })?;
        parsed.push(TextEdit {
            range,
            new_text: new_text.to_string(),
        });
    }
    Ok(parsed)
}

fn parse_document_changes(value: &Value) -> Result<Vec<RawDocumentEdit>, WorkspaceEditError> {
    let changes = value
        .as_array()
        .ok_or_else(|| malformed("WorkspaceEdit documentChanges must be an array"))?;
    let mut out = Vec::with_capacity(changes.len());
    for (group, change) in changes.iter().enumerate() {
        let object = change
            .as_object()
            .ok_or_else(|| malformed(format!("WorkspaceEdit documentChanges[{group}] must be an object")))?;
        if let Some(kind) = object.get("kind").and_then(Value::as_str) {
            let uri = object
                .get("uri")
                .and_then(Value::as_str)
                .or_else(|| object.get("oldUri").and_then(Value::as_str))
                .or_else(|| object.get("newUri").and_then(Value::as_str))
                .map(str::to_string);
            return Err(WorkspaceEditError::UnsupportedOperation {
                kind: kind.to_string(),
                uri,
            });
        }
        let text_document = object
            .get("textDocument")
            .and_then(Value::as_object)
            .ok_or_else(|| {
                malformed(format!(
                    "WorkspaceEdit documentChanges[{group}] is not a text document edit"
                ))
            })?;
        let uri = text_document
            .get("uri")
            .and_then(Value::as_str)
            .ok_or_else(|| {
                malformed(format!(
                    "WorkspaceEdit documentChanges[{group}] textDocument is missing uri"
                ))
            })?;
        let version = match text_document.get("version") {
            None | Some(Value::Null) => None,
            Some(value) => Some(value.as_i64().ok_or_else(|| {
                malformed(format!(
                    "WorkspaceEdit documentChanges[{group}] for {uri} has a non-integer version"
                ))
            })?),
        };
        let edits = parse_edits(object.get("edits"), uri, group)?;
        out.push(RawDocumentEdit {
            uri: uri.to_string(),
            version,
            edits,
        });
    }
    Ok(out)
}

/// Parse an LSP `WorkspaceEdit` into per-document raw edits. Resource
/// operations and malformed entries are rejected with typed errors.
pub fn parse_workspace_edit(value: &Value) -> Result<Vec<RawDocumentEdit>, WorkspaceEditError> {
    let object = value
        .as_object()
        .ok_or_else(|| malformed("WorkspaceEdit must be an object"))?;
    let mut out = Vec::new();
    if let Some(document_changes) = object.get("documentChanges").filter(|value| !value.is_null()) {
        out.extend(parse_document_changes(document_changes)?);
    }
    if let Some(changes) = object.get("changes").filter(|value| !value.is_null()) {
        let changes = changes
            .as_object()
            .ok_or_else(|| malformed("WorkspaceEdit changes must be an object"))?;
        for (uri, edits) in changes {
            let edits = parse_edits(Some(edits), uri, 0)?;
            out.push(RawDocumentEdit {
                uri: uri.clone(),
                version: None,
                edits,
            });
        }
    }
    Ok(out)
}
