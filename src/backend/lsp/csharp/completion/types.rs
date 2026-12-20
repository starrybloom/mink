//! Lean C# completion models and Roslyn response parsing.
//!
//! Unknown server fields are ignored. Items keep actionable edit data:
//! `insert_text` plus the UTF-16 `replacement_range` to overwrite. When the
//! server omits a `textEdit`, the range is derived from the trailing
//! identifier at the caret so the receiver before it is preserved.

use serde::{Deserialize, Serialize};
use serde_json::Value;

use super::imports::filter_import_edits;
use crate::csharp::requests::{Position, Range, utf16_to_byte};

/// One text replacement in an LSP document edit.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, uniffi::Record)]
pub struct TextEdit {
    pub range: Range,
    #[serde(rename = "newText")]
    pub new_text: String,
}

/// One completion suggestion with its concrete replacement range.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, uniffi::Record)]
pub struct CompletionItem {
    pub label: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub kind: Option<u32>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub detail: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub documentation: Option<String>,
    #[serde(rename = "insertText")]
    pub insert_text: String,
    #[serde(rename = "replacementRange")]
    pub replacement_range: Range,
    #[serde(rename = "additionalTextEdits", default)]
    pub additional_text_edits: Vec<TextEdit>,
    #[serde(rename = "sortText", default, skip_serializing_if = "Option::is_none")]
    pub sort_text: Option<String>,
    #[serde(
        rename = "filterText",
        default,
        skip_serializing_if = "Option::is_none"
    )]
    pub filter_text: Option<String>,
    #[serde(default)]
    pub preselect: bool,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub resolve_data: Option<String>,
}

/// Completion items plus whether the server marked the list incomplete.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, uniffi::Record)]
pub struct CompletionResult {
    pub items: Vec<CompletionItem>,
    #[serde(rename = "isIncomplete")]
    pub is_incomplete: bool,
}

#[derive(Debug, Default)]
struct ItemDefaults {
    edit_range: Option<Range>,
    data: Option<Value>,
}

fn parse_edit_range(value: &Value) -> Option<Range> {
    Range::from_json(value)
        .or_else(|| value.get("replace").and_then(Range::from_json))
        .or_else(|| value.get("insert").and_then(Range::from_json))
}

fn parse_text_edit(value: &Value) -> Option<TextEdit> {
    let new_text = value.get("newText")?.as_str()?.to_string();
    let range = value
        .get("range")
        .and_then(Range::from_json)
        .or_else(|| value.get("replace").and_then(Range::from_json))
        .or_else(|| value.get("insert").and_then(Range::from_json))?;
    Some(TextEdit { range, new_text })
}

fn parse_defaults(value: &Value) -> ItemDefaults {
    ItemDefaults {
        data: value.get("data").cloned(),
        edit_range: value.get("editRange").and_then(parse_edit_range),
    }
}

fn parse_documentation_piece(value: &Value) -> Option<String> {
    match value {
        Value::String(text) => Some(text.clone()),
        Value::Object(object) => object
            .get("value")
            .and_then(Value::as_str)
            .map(str::to_string),
        _ => None,
    }
}

fn parse_documentation(value: Option<&Value>) -> Option<String> {
    match value? {
        Value::Null => None,
        Value::Array(items) => {
            let parts: Vec<String> = items
                .iter()
                .filter_map(parse_documentation_piece)
                .filter(|piece| !piece.is_empty())
                .collect();
            (!parts.is_empty()).then(|| parts.join("\n\n"))
        }
        other => parse_documentation_piece(other),
    }
}

fn string_field(object: &serde_json::Map<String, Value>, key: &str) -> Option<String> {
    object.get(key).and_then(Value::as_str).map(str::to_string)
}

fn parse_item(
    value: &Value,
    defaults: &ItemDefaults,
    source: &str,
    caret: Position,
) -> Option<CompletionItem> {
    let object = value.as_object()?;
    let label = string_field(object, "label")?;
    let kind = object
        .get("kind")
        .and_then(Value::as_u64)
        .and_then(|kind| u32::try_from(kind).ok());
    let description = value["labelDetails"]["description"].as_str();
    let detail = description
        .map(str::to_owned)
        .or_else(|| string_field(object, "detail"));
    let documentation = parse_documentation(object.get("documentation"));

    let text_edit = object.get("textEdit").and_then(parse_text_edit);
    let (insert_text, replacement_range) = match text_edit {
        Some(edit) => (edit.new_text, edit.range),
        None => {
            let insert_text = string_field(object, "textEditText")
                .or_else(|| string_field(object, "insertText"))
                .unwrap_or_else(|| label.clone());
            let range = defaults
                .edit_range
                .unwrap_or_else(|| trailing_identifier_range(source, caret));
            (insert_text, range)
        }
    };

    let additional = match object.get("additionalTextEdits") {
        None | Some(Value::Null) => Vec::new(),
        Some(edits) => edits
            .as_array()?
            .iter()
            .map(parse_text_edit)
            .collect::<Option<Vec<_>>>()?,
    };
    let additional_text_edits = filter_import_edits(additional, source);

    let resolve_data = object
        .get("data")
        .or(defaults.data.as_ref())
        .filter(|_| documentation.is_none() || description.is_some())
        .map(|data| {
            let mut item = value.clone();
            item["data"] = data.clone();
            item.to_string()
        });
    Some(CompletionItem {
        resolve_data,
        label,
        kind,
        detail,
        documentation,
        insert_text,
        replacement_range,
        additional_text_edits,
        sort_text: string_field(object, "sortText"),
        preselect: value["preselect"].as_bool().unwrap_or(false),
        filter_text: string_field(object, "filterText"),
    })
}

/// Parse a `CompletionList` or bare completion-item array.
pub fn parse_completion(value: &Value, source: &str, caret: Position) -> CompletionResult {
    let (items, is_incomplete, defaults) = match value {
        Value::Array(items) => (Some(items.as_slice()), false, ItemDefaults::default()),
        Value::Object(object) => (
            object
                .get("items")
                .and_then(Value::as_array)
                .map(Vec::as_slice),
            object
                .get("isIncomplete")
                .and_then(Value::as_bool)
                .unwrap_or(false),
            object
                .get("itemDefaults")
                .map(parse_defaults)
                .unwrap_or_default(),
        ),
        _ => (None, false, ItemDefaults::default()),
    };
    let mut parsed = Vec::with_capacity(items.map_or(0, |items| items.len()));
    if let Some(items) = items {
        let mut defaults = defaults;
        defaults
            .edit_range
            .get_or_insert_with(|| trailing_identifier_range(source, caret));
        parsed.extend(
            items
                .iter()
                .filter_map(|item| parse_item(item, &defaults, source, caret)),
        );
    }
    if parsed.iter().any(|item| item.sort_text.is_some()) {
        parsed.sort_by(|a, b| {
            a.sort_text
                .as_ref()
                .unwrap_or(&a.label)
                .cmp(b.sort_text.as_ref().unwrap_or(&b.label))
        });
    }
    CompletionResult {
        items: parsed,
        is_incomplete,
    }
}

/// The requested line, excluding a trailing `\r`.
fn line_at(source: &str, line: u32) -> &str {
    source
        .split('\n')
        .nth(line as usize)
        .map_or("", |segment| segment.trim_end_matches('\r'))
}

/// Replacement range for the trailing C# identifier at `caret`.
///
/// The receiver before a member separator is never included, so accepting a
/// completion replaces only the typed prefix once. An empty prefix yields an
/// insertion point at the caret.
pub fn trailing_identifier_range(source: &str, caret: Position) -> Range {
    let line_text = line_at(source, caret.line);
    let column_byte = utf16_to_byte(line_text, caret.character as usize);
    let before = &line_text[..column_byte];
    let mut start_byte = column_byte;
    for (index, ch) in before.char_indices().rev() {
        if ch.is_alphanumeric() || ch == '_' {
            start_byte = index;
        } else if ch == '@' && start_byte == index + ch.len_utf8() {
            start_byte = index;
            break;
        } else {
            break;
        }
    }
    let start_character = before[..start_byte].encode_utf16().count() as u32;
    let end_character = before.encode_utf16().count() as u32;
    Range::new(
        Position::new(caret.line, start_character),
        Position::new(caret.line, end_character),
    )
}
