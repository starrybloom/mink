//! Request/notification parameter builders and UTF-8/UTF-16 position helpers.
//!
//! LSP positions are UTF-16 code units (`line`, `character`); every helper
//! here converts at character boundaries so astral surrogate pairs and
//! multi-byte scalar values are never split.

use std::path::{Path, PathBuf};

use serde::{Deserialize, Serialize};
use serde_json::{Value, json};

use super::capabilities::client_capabilities;

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub struct Position {
    pub line: u32,
    pub character: u32,
}

impl Position {
    pub const fn new(line: u32, character: u32) -> Self {
        Self { line, character }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub struct Range {
    pub start: Position,
    pub end: Position,
}

impl Range {
    pub const fn new(start: Position, end: Position) -> Self {
        Self { start, end }
    }
}

/// One LSP diagnostic, decoded from the JSON payload while keeping unknown
/// server fields out of the lean engine.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct Diagnostic {
    pub range: Range,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub severity: Option<u32>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub code: Option<Value>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub source: Option<String>,
    pub message: String,
    #[serde(
        default,
        rename = "relatedInformation",
        skip_serializing_if = "Option::is_none"
    )]
    pub related_information: Option<Value>,
}

pub fn did_open_params(uri: &str, version: i64, text: &str) -> Value {
    json!({
        "textDocument": { "uri": uri, "languageId": "csharp", "version": version, "text": text }
    })
}

pub fn did_change_params(uri: &str, version: i64, text: &str) -> Value {
    json!({
        "textDocument": { "uri": uri, "version": version },
        "contentChanges": [ { "text": text } ]
    })
}

pub fn did_close_params(uri: &str) -> Value {
    json!({ "textDocument": { "uri": uri } })
}

/// One incremental `textDocument/didChange` content change.
pub fn did_change_incremental_params(
    uri: &str,
    version: i64,
    range: Range,
    new_text: &str,
) -> Value {
    json!({
        "textDocument": { "uri": uri, "version": version },
        "contentChanges": [{
            "range": {
                "start": { "line": range.start.line, "character": range.start.character },
                "end": { "line": range.end.line, "character": range.end.character }
            },
            "text": new_text
        }]
    })
}

/// `initialize` parameters: process id omitted (null), an explicit root URI
/// and optional workspace folder. Roslyn takes no `initializationOptions`.
pub fn initialize_params(root_uri: Option<&str>, workspace_name: Option<&str>) -> Value {
    let workspace_folders = root_uri.map(|uri| {
        json!([{
            "uri": uri,
            "name": workspace_name.unwrap_or("workspace")
        }])
    });
    json!({
        "processId": null,
        "rootUri": root_uri,
        "workspaceFolders": workspace_folders,
        "capabilities": client_capabilities()
    })
}

/// `solution/open` notification parameters: Roslyn opens a `.sln`/`.slnx`
/// solution natively.
pub fn solution_open_params(solution_uri: &str) -> Value {
    json!({ "solution": solution_uri })
}

/// `project/open` notification parameters for one or more `.csproj` files.
pub fn project_open_params(project_uris: &[String]) -> Value {
    json!({ "projects": project_uris })
}

pub fn references_params(position: Position, include_declaration: bool) -> Value {
    json!({
        "position": { "line": position.line, "character": position.character },
        "context": { "includeDeclaration": include_declaration }
    })
}

#[inline]
fn floor_boundary(text: &str, offset: usize) -> usize {
    let mut offset = offset.min(text.len());
    while offset > 0 && !text.is_char_boundary(offset) {
        offset -= 1;
    }
    offset
}

#[inline]
fn ceil_boundary(text: &str, offset: usize) -> usize {
    let mut offset = offset.min(text.len());
    while offset < text.len() && !text.is_char_boundary(offset) {
        offset += 1;
    }
    offset
}

/// Number of UTF-16 code units preceding `byte` in `text`. Offsets inside a
/// multi-byte character are floored to the preceding character boundary.
pub fn byte_to_utf16(text: &str, byte: usize) -> usize {
    let byte = floor_boundary(text, byte);
    text[..byte].encode_utf16().count()
}

/// Byte offset of the character boundary at or before `utf16` code units.
pub fn utf16_to_byte(text: &str, utf16: usize) -> usize {
    let mut units = 0;
    let mut byte = 0;
    for ch in text.chars() {
        let width = ch.len_utf16();
        if units + width > utf16 {
            break;
        }
        units += width;
        byte += ch.len_utf8();
    }
    byte
}

/// Convert a byte offset in the authoritative buffer to an LSP UTF-16
/// position (`line`, `character`). Offsets inside a character are floored.
pub fn position(text: &str, offset: usize) -> Position {
    let offset = floor_boundary(text, offset);
    let before = &text[..offset];
    let line = before.bytes().filter(|b| *b == b'\n').count() as u32;
    let column = before
        .rsplit('\n')
        .next()
        .unwrap_or("")
        .encode_utf16()
        .count() as u32;
    Position::new(line, column)
}

/// Compute a minimal single-range incremental edit turning `old_text` into
/// `new_text`, returning the UTF-16 range in `old_text` and the replacement
/// slice borrowed from `new_text`.
///
/// The common prefix and non-overlapping common suffix are matched on UTF-8
/// character boundaries, so multi-byte characters, astral surrogate pairs
/// and combining marks are never split. Returns `None` when the texts are
/// identical.
pub fn compute_incremental_change<'a>(
    old_text: &str,
    new_text: &'a str,
) -> Option<(Range, &'a str)> {
    if old_text == new_text {
        return None;
    }
    let old = old_text.as_bytes();
    let new = new_text.as_bytes();
    let mut prefix = 0usize;
    while prefix < old.len() && prefix < new.len() && old[prefix] == new[prefix] {
        prefix += 1;
    }
    let prefix = floor_boundary(old_text, prefix);

    let mut old_end = old.len();
    let mut new_end = new.len();
    while old_end > prefix && new_end > prefix && old[old_end - 1] == new[new_end - 1] {
        old_end -= 1;
        new_end -= 1;
    }
    let old_end = ceil_boundary(old_text, old_end).max(prefix);
    let new_end = ceil_boundary(new_text, new_end).max(prefix);

    let range = Range::new(position(old_text, prefix), position(old_text, old_end));
    Some((range, &new_text[prefix..new_end]))
}

/// `file://` URI for a filesystem path, percent-encoding bytes outside the
/// URL-safe set (including spaces and non-ASCII UTF-8 bytes).
pub fn file_uri(path: &Path) -> String {
    let mut text = path.to_string_lossy().replace('\\', "/");
    if !text.starts_with('/') {
        text.insert(0, '/');
    }
    let mut uri = "file://".to_string();
    for b in text.bytes() {
        if b.is_ascii_alphanumeric() || b"/-._~:".contains(&b) {
            uri.push(b as char);
        } else {
            uri.push_str(&format!("%{b:02X}"));
        }
    }
    uri
}

/// Decode a `file://` URI back into a path.
pub fn uri_path(uri: &str) -> Option<PathBuf> {
    let text = uri.strip_prefix("file://")?;
    if !text.starts_with('/') {
        return None;
    }
    let mut out = Vec::new();
    let mut bytes = text.bytes();
    while let Some(c) = bytes.next() {
        if c == b'%' {
            let high = bytes.next()?;
            let low = bytes.next()?;
            out.push((high as char).to_digit(16)? as u8 * 16 + (low as char).to_digit(16)? as u8);
        } else {
            out.push(c);
        }
    }
    let path = String::from_utf8(out).ok()?;
    #[cfg(windows)]
    let path = if path.as_bytes().get(2) == Some(&b':') {
        path[1..].to_string()
    } else {
        path
    };
    Some(path.into())
}
