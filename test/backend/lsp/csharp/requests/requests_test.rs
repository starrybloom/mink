use mink_lsp::csharp::requests::{
    Diagnostic, Position, Range, byte_to_utf16, compute_incremental_change,
    did_change_incremental_params, did_change_params, did_close_params, did_open_params, file_uri,
    initialize_params, position, uri_path, utf16_to_byte,
};
use serde_json::{Value, json};
use std::path::Path;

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
fn edits_use_logical_lines_and_do_not_split_crlf() {
    assert_eq!(
        range_of("a\rb\r\n😀", "a\rb\r\n😀C"),
        Some(edit(2, 2, 2, 2, "C"))
    );
    assert_eq!(range_of("a\r\nb", "a\nb"), Some(edit(0, 1, 1, 0, "\n")));
    assert_eq!(range_of("a\r\nb", "a\rb"), Some(edit(0, 1, 1, 0, "\r")));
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
