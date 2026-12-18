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

#[cfg(test)]
mod tests {
    use super::*;

    fn range_of(old: &str, new: &str) -> Option<(Range, String)> {
        compute_incremental_change(old, new).map(|(range, inserted)| (range, inserted.to_string()))
    }

    fn at(line: u32, character: u32) -> Position {
        Position::new(line, character)
    }

    fn edit(sl: u32, sc: u32, el: u32, ec: u32, text: &str) -> (Range, String) {
        (Range::new(at(sl, sc), at(el, ec)), text.to_string())
    }

    #[test]
    fn incremental_change_handles_insert_delete_and_replace() {
        assert_eq!(
            range_of("abc", "abXc"),
            Some(edit(0, 2, 0, 2, "X")),
            "single-character insertion"
        );
        assert_eq!(
            range_of("abXc", "abc"),
            Some(edit(0, 2, 0, 3, "")),
            "single-character deletion"
        );
        assert_eq!(
            range_of("hello world", "hello brave world"),
            Some(edit(0, 6, 0, 6, "brave ")),
            "middle insertion"
        );
        assert_eq!(range_of("same", "same"), None, "no-op returns None");
    }

    #[test]
    fn incremental_change_spans_multiline_edits() {
        let old = "line one\nline two\nline three\n";
        let new = "line one\nline 2\nline three\n";
        assert_eq!(range_of(old, new), Some(edit(1, 5, 1, 8, "2")));
    }

    #[test]
    fn incremental_change_preserves_astral_and_multibyte_boundaries() {
        assert_eq!(
            range_of("a😀b", "a😀Xb"),
            Some(edit(0, 3, 0, 3, "X")),
            "surrogate pair before the insertion point"
        );
        assert_eq!(
            range_of("a😀b", "ab"),
            Some(edit(0, 1, 0, 3, "")),
            "deleting an astral character"
        );
        assert_eq!(
            range_of("aé", "aè"),
            Some(edit(0, 1, 0, 2, "è")),
            "multi-byte characters sharing a byte prefix"
        );
        assert_eq!(
            range_of("e\u{301}x", "e\u{301}y"),
            Some(edit(0, 2, 0, 3, "y")),
            "combining mark before the edit"
        );
    }

    #[test]
    fn incremental_change_never_splits_a_character() {
        for (old, new) in [
            ("aé", "aè"),
            ("😀", "😁"),
            ("a\u{301}", "a\u{300}"),
            ("x界y", "x界z"),
        ] {
            let (range, inserted) = compute_incremental_change(old, new).unwrap();
            // Applying the edit in UTF-16 coordinates must reconstruct the new text.
            let start = utf16_line_col_to_byte(old, range.start);
            let end = utf16_line_col_to_byte(old, range.end);
            let mut updated = old.to_string();
            updated.replace_range(start..end, inserted);
            assert_eq!(updated, new, "old={old:?} new={new:?} range={range:?}");
        }
    }

    fn utf16_line_col_to_byte(text: &str, position: Position) -> usize {
        let mut offset = 0;
        for (line, segment) in text.split_inclusive('\n').enumerate() {
            if line as u32 == position.line {
                return offset + utf16_to_byte(segment, position.character as usize);
            }
            offset += segment.len();
        }
        text.len()
    }

    #[test]
    fn utf16_positions_round_trip_for_lsp_ranges() {
        let text = "a😀e\u{301}界\n";
        let byte = text.find('界').unwrap();
        let utf16 = byte_to_utf16(text, byte);
        assert_eq!(utf16_to_byte(text, utf16), byte);
        assert_eq!(utf16, 5);
    }

    #[test]
    fn unicode_positions_use_utf16_surrogate_columns() {
        let text = "class A { string s = \"😀\"; }\n";
        let offset = text.find('😀').unwrap() + '😀'.len_utf8();
        let pos = position(text, offset);
        assert_eq!(pos.line, 0);
        assert_eq!(pos.character, 24, "the emoji occupies two UTF-16 units");

        let second_line = position("first\n😀x", 6 + '😀'.len_utf8());
        assert_eq!(second_line, Position::new(1, 2));
    }

    #[test]
    fn file_uri_round_trips_paths_with_special_characters() {
        let path = Path::new("/w/My Project/naïve#1.cs");
        let uri = file_uri(path);
        assert!(uri.starts_with("file:///w/My%20Project/"));
        assert_eq!(uri_path(&uri).unwrap(), path);
        assert_eq!(uri_path("https://example.com/a.cs"), None);
        assert_eq!(uri_path("file://relative.cs"), None);
    }

    #[test]
    fn did_open_and_change_params_carry_versions_and_text() {
        let open = did_open_params("file:///a.cs", 1, "class A {}\n");
        assert_eq!(open["textDocument"]["languageId"], "csharp");
        assert_eq!(open["textDocument"]["version"], 1);
        assert_eq!(open["textDocument"]["text"], "class A {}\n");

        let change = did_change_params("file:///a.cs", 2, "class AB {}\n");
        assert_eq!(change["textDocument"]["version"], 2);
        assert_eq!(change["contentChanges"][0]["text"], "class AB {}\n");

        let incremental = did_change_incremental_params(
            "file:///a.cs",
            2,
            Range::new(Position::new(0, 7), Position::new(0, 7)),
            "B",
        );
        assert_eq!(
            incremental["contentChanges"][0]["range"]["start"],
            json!({ "line": 0, "character": 7 })
        );
        assert_eq!(incremental["contentChanges"][0]["text"], "B");

        assert_eq!(
            did_close_params("file:///a.cs")["textDocument"]["uri"],
            "file:///a.cs"
        );
    }

    #[test]
    fn initialize_params_carry_the_root_uri_and_workspace_folder() {
        let params = initialize_params(Some("file:///w"), Some("Demo"));
        assert_eq!(params["processId"], Value::Null);
        assert_eq!(params["rootUri"], "file:///w");
        assert_eq!(params["workspaceFolders"][0]["uri"], "file:///w");
        assert_eq!(params["workspaceFolders"][0]["name"], "Demo");
        assert!(params["capabilities"].is_object());
        assert!(
            params.get("initializationOptions").is_none(),
            "Roslyn takes no custom initialization options"
        );
        assert_eq!(
            params["capabilities"]["general"]["positionEncodings"],
            json!(["utf-16"])
        );

        let bare = initialize_params(None, None);
        assert_eq!(bare["rootUri"], Value::Null);
        assert!(bare["workspaceFolders"].is_null());
    }

    #[test]
    fn diagnostic_decodes_optional_fields() {
        let diagnostic: Diagnostic = serde_json::from_value(json!({
            "range": {
                "start": { "line": 1, "character": 2 },
                "end": { "line": 1, "character": 4 }
            },
            "severity": 2,
            "message": "unused"
        }))
        .unwrap();
        assert_eq!(diagnostic.severity, Some(2));
        assert_eq!(diagnostic.message, "unused");
        assert_eq!(diagnostic.range.start, Position::new(1, 2));
    }
}
