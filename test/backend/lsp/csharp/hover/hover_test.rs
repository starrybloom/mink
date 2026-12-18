use mink_lsp::csharp::hover::{Hover, hover_params, parse_hover};
use mink_lsp::csharp::requests::{Position, Range};
use serde_json::{Value, json};

fn at(line: u32, character: u32) -> Position {
    Position::new(line, character)
}

fn range(sl: u32, sc: u32, el: u32, ec: u32) -> Range {
    Range::new(at(sl, sc), at(el, ec))
}

fn range_json(sl: u32, sc: u32, el: u32, ec: u32) -> Value {
    json!({
        "start": { "line": sl, "character": sc },
        "end": { "line": el, "character": ec }
    })
}

#[test]
fn hover_params_target_uri_and_position() {
    let params = hover_params("file:///w/Program.cs", at(7, 3));
    assert_eq!(params["textDocument"]["uri"], "file:///w/Program.cs");
    assert_eq!(params["position"], json!({ "line": 7, "character": 3 }));
    assert!(params.get("context").is_none());
}

#[test]
fn parses_roslyn_markup_content_and_range() {
    let value = json!({
        "contents": {
            "kind": "markdown",
            "value": "```csharp\nvoid Console.WriteLine(string value)\n```\nWrites `value` to the console."
        },
        "range": range_json(4, 16, 4, 22),
        "unknownField": true
    });

    assert_eq!(
        parse_hover(&value),
        Some(Hover {
            contents: "```csharp\nvoid Console.WriteLine(string value)\n```\nWrites `value` to the console."
                .to_string(),
            range: Some(range(4, 16, 4, 22)),
        })
    );
}

#[test]
fn parses_plain_string_contents_without_range() {
    let value = json!({ "contents": "void M()" });
    assert_eq!(
        parse_hover(&value),
        Some(Hover {
            contents: "void M()".to_string(),
            range: None,
        })
    );
}

#[test]
fn parses_marked_string_arrays_by_joining_pieces() {
    let value = json!({
        "contents": [
            { "language": "csharp", "value": "int Count { get; }" },
            "The current count."
        ]
    });
    assert_eq!(
        parse_hover(&value),
        Some(Hover {
            contents: "int Count { get; }\n\nThe current count.".to_string(),
            range: None,
        })
    );
}

#[test]
fn null_empty_and_malformed_hover_responses_return_none() {
    assert_eq!(parse_hover(&Value::Null), None);
    assert_eq!(parse_hover(&json!({})), None);
    assert_eq!(parse_hover(&json!({ "contents": "" })), None);
    assert_eq!(
        parse_hover(&json!({ "contents": { "kind": "markdown", "value": "   " } })),
        None
    );
    assert_eq!(parse_hover(&json!({ "contents": 42 })), None);
    assert_eq!(parse_hover(&json!({ "contents": [] })), None);
}

#[test]
fn tolerates_invalid_range_without_dropping_contents() {
    let value = json!({
        "contents": { "kind": "plaintext", "value": "class Program" },
        "range": { "start": { "line": "bad", "character": 0 }, "end": { "line": 1, "character": 1 } }
    });
    assert_eq!(
        parse_hover(&value),
        Some(Hover {
            contents: "class Program".to_string(),
            range: None,
        })
    );
}
