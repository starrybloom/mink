use mink_lsp::csharp::completion::CompletionReason;
use std::sync::mpsc;
use std::time::Duration;

use mink_lsp::csharp::capabilities::{DEFAULT_REQUEST_TIMEOUT, LSP_METHOD_COMPLETION};
use mink_lsp::csharp::completion::{
    CompletionItem, CompletionResult, TextEdit, completion_params, existing_imports,
    filter_import_edits, normalize_using, parse_completion, trailing_identifier_range,
};
use mink_lsp::csharp::requests::{Position, Range, TypedRequest};
use mink_lsp::csharp::session::await_reply;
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

fn edit(sl: u32, sc: u32, el: u32, ec: u32, new_text: &str) -> TextEdit {
    TextEdit {
        range: range(sl, sc, el, ec),
        new_text: new_text.to_string(),
    }
}

#[test]
fn completion_params_target_uri_and_position() {
    let params = completion_params(
        "file:///w/Program.cs",
        at(4, 12),
        CompletionReason::Explicit,
    );
    assert_eq!(params["textDocument"]["uri"], "file:///w/Program.cs");
    assert_eq!(params["position"], json!({ "line": 4, "character": 12 }));
    assert_eq!(params["context"]["triggerKind"], 1);
}

#[test]
fn parses_roslyn_completion_list_into_lean_items() {
    let source = "using System;\n\nclass Program {\n    static void Main() {\n        Console.Wr\n    }\n}\n";
    let value = json!({
        "isIncomplete": true,
        "items": [{
            "label": "WriteLine",
            "kind": 2,
            "detail": "void Console.WriteLine(string value)",
            "documentation": { "kind": "markdown", "value": "Writes `value`." },
            "textEdit": {
                "range": range_json(4, 16, 4, 18),
                "newText": "WriteLine"
            },
            "additionalTextEdits": [],
            "sortText": "1",
            "filterText": "WriteLine",
            "insertTextFormat": 1,
            "data": { "roslyn": { "provider": "member" } }
        }],
        "itemDefaults": { "commitCharacters": [".", ";"] }
    });

    let result = parse_completion(&value, source, at(4, 18));
    assert!(result.is_incomplete);
    assert_eq!(
        result.items,
        vec![CompletionItem {
            label: "WriteLine".to_string(),
            kind: Some(2),
            detail: Some("void Console.WriteLine(string value)".to_string()),
            documentation: Some("Writes `value`.".to_string()),
            insert_text: "WriteLine".to_string(),
            replacement_range: range(4, 16, 4, 18),
            additional_text_edits: vec![],
            sort_text: Some("1".to_string()),
            preselect: false,
            resolve_data: None,
            filter_text: Some("WriteLine".to_string()),
        }]
    );
}

#[test]
fn insert_text_fallback_replaces_only_trailing_identifier() {
    let source = "class A {\n  void M() { Console.Wr\n}\n";
    let value = json!([
        {
            "label": "WriteLine",
            "kind": 2,
            "insertText": "WriteLine"
        },
        {
            "label": "Write",
            "insertText": "Write"
        }
    ]);

    let result = parse_completion(&value, source, at(1, 23));
    assert!(!result.is_incomplete, "a bare array is a complete list");
    assert_eq!(result.items.len(), 2);
    assert_eq!(result.items[0].insert_text, "WriteLine");
    assert_eq!(result.items[0].replacement_range, range(1, 21, 1, 23));
    assert_eq!(result.items[1].insert_text, "Write");
    assert_eq!(result.items[1].replacement_range, range(1, 21, 1, 23));
}

#[test]
fn empty_prefix_and_label_fallback_replace_nothing_and_use_label() {
    let source = "Console.";
    let value = json!([{ "label": "WriteLine" }]);
    let result = parse_completion(&value, source, at(0, 8));
    assert_eq!(result.items[0].insert_text, "WriteLine");
    assert_eq!(result.items[0].replacement_range, range(0, 8, 0, 8));
}

#[test]
fn trailing_identifier_range_handles_unicode_verbatim_and_multiline() {
    assert_eq!(
        trailing_identifier_range("a\rb\r\nname.Len", at(2, 8)),
        range(2, 5, 2, 8)
    );
    assert_eq!(
        trailing_identifier_range("Console.é1", at(0, 10)),
        range(0, 8, 0, 10)
    );
    assert_eq!(
        trailing_identifier_range("obj.@class", at(0, 10)),
        range(0, 4, 0, 10)
    );
    assert_eq!(
        trailing_identifier_range("x = foo_2", at(0, 9)),
        range(0, 4, 0, 9)
    );
    assert_eq!(
        trailing_identifier_range("Console.Wri\n  next", at(1, 4)),
        range(1, 2, 1, 4)
    );
    assert_eq!(
        trailing_identifier_range("😀 obj.Wri", at(0, 10)),
        range(0, 7, 0, 10)
    );
}

#[test]
fn text_edit_takes_precedence_and_supports_replace_ranges() {
    let source = "Console.Wr";
    let value = json!([
        {
            "label": "WriteLine",
            "insertText": "ignored",
            "textEdit": {
                "range": range_json(0, 8, 0, 10),
                "newText": "WriteLine"
            }
        },
        {
            "label": "WriteAll",
            "textEdit": {
                "insert": range_json(0, 8, 0, 8),
                "replace": range_json(0, 8, 0, 10),
                "newText": "WriteAll"
            }
        }
    ]);

    let result = parse_completion(&value, source, at(0, 10));
    assert_eq!(result.items[0].insert_text, "WriteLine");
    assert_eq!(result.items[0].replacement_range, range(0, 8, 0, 10));
    assert_eq!(result.items[1].insert_text, "WriteAll");
    assert_eq!(result.items[1].replacement_range, range(0, 8, 0, 10));
}

#[test]
fn item_defaults_edit_range_is_used_without_text_edit() {
    let source = "Console.Wr";
    let value = json!({
        "isIncomplete": false,
        "itemDefaults": { "editRange": range_json(0, 8, 0, 10) },
        "items": [
            { "label": "WriteLine", "insertText": "WriteLine" },
            { "label": "Write", "textEditText": "Write" },
            { "label": "W", "textEdit": { "range": range_json(0, 8, 0, 10), "newText": "W" } }
        ]
    });

    let result = parse_completion(&value, source, at(0, 10));
    assert_eq!(result.items[0].insert_text, "WriteLine");
    assert_eq!(result.items[0].replacement_range, range(0, 8, 0, 10));
    assert_eq!(result.items[1].insert_text, "Write");
    assert_eq!(result.items[1].replacement_range, range(0, 8, 0, 10));
    assert_eq!(result.items[2].insert_text, "W");
    assert_eq!(result.items[2].replacement_range, range(0, 8, 0, 10));
}

#[test]
fn documentation_accepts_string_markup_and_marked_string_arrays() {
    let value = json!([
        { "label": "A", "documentation": "plain docs" },
        { "label": "B", "documentation": { "kind": "markdown", "value": "**bold**" } },
        { "label": "C", "documentation": ["line one", { "language": "csharp", "value": "void C()" }] },
        { "label": "D", "documentation": { "kind": "plaintext", "value": "plain" } },
        { "label": "E", "documentation": null }
    ]);

    let result = parse_completion(&value, "", at(0, 0));
    assert_eq!(result.items[0].documentation.as_deref(), Some("plain docs"));
    assert_eq!(result.items[1].documentation.as_deref(), Some("**bold**"));
    assert_eq!(
        result.items[2].documentation.as_deref(),
        Some("line one\n\nvoid C()")
    );
    assert_eq!(result.items[3].documentation.as_deref(), Some("plain"));
    assert_eq!(result.items[4].documentation, None);
}

#[test]
fn additional_text_edits_keep_new_imports_and_drop_existing_ones() {
    let source = "using System;\nusing System.Text;\n\nclass Program {}\n";
    let edit_json = |new_text: &str| {
        json!({
            "range": range_json(0, 0, 0, 0),
            "newText": new_text
        })
    };
    let value = json!([{
        "label": "StringBuilder",
        "insertText": "StringBuilder",
        "additionalTextEdits": [
            edit_json("using System;\n"),
            edit_json("  USING System.Text ; "),
            edit_json("using System.Collections.Generic;\n"),
            edit_json("using System.Collections.Generic;"),
            edit_json("global::System.")
        ]
    }]);

    let result = parse_completion(&value, source, at(0, 0));
    let kept: Vec<&str> = result.items[0]
        .additional_text_edits
        .iter()
        .map(|edit| edit.new_text.as_str())
        .collect();
    assert_eq!(
        kept,
        vec!["using System.Collections.Generic;\n", "global::System."]
    );
    assert_eq!(
        result.items[0].additional_text_edits[0].range,
        range(0, 0, 0, 0)
    );
}

#[test]
fn imports_normalize_using_directives_case_insensitively() {
    assert_eq!(
        normalize_using("  USING System.Text ; "),
        Some("system.text".to_string())
    );
    assert_eq!(
        normalize_using("using static System.Math;\n"),
        Some("static system.math".to_string())
    );
    assert_eq!(
        normalize_using("global using System;"),
        Some("system".to_string())
    );
    assert_eq!(normalize_using("usingFoo;"), None);
    assert_eq!(normalize_using("var x = 1;"), None);
    assert_eq!(normalize_using(""), None);

    let imports = existing_imports(
        "using System;\r\n  using System.Linq ;\nnamespace N {}\nusing static System.Math;\n",
    );
    assert!(imports.contains("system"));
    assert!(imports.contains("system.linq"));
    assert!(imports.contains("static system.math"));
    assert_eq!(imports.len(), 3);
}

#[test]
fn filter_import_edits_drops_duplicates_and_rewrites_mixed_using_blocks() {
    let source = "using System;\n\nclass Program {}\n";
    let kept = filter_import_edits(
        vec![
            edit(0, 0, 0, 0, "using System;\n"),
            edit(0, 0, 0, 0, "using System.Linq;\n"),
            edit(0, 0, 0, 0, "using System.Text;\nusing System;\n"),
            edit(0, 0, 0, 0, "global::System."),
        ],
        source,
    );
    let texts: Vec<&str> = kept.iter().map(|edit| edit.new_text.as_str()).collect();
    assert_eq!(
        texts,
        vec![
            "using System.Linq;\n",
            "using System.Text;\n",
            "global::System."
        ]
    );
}

#[test]
fn tolerates_null_empty_and_malformed_items() {
    assert_eq!(
        parse_completion(&Value::Null, "", at(0, 0)),
        CompletionResult {
            items: vec![],
            is_incomplete: false,
        }
    );
    let value = json!({
        "items": [
            { "kind": 2 },
            { "label": "Good", "kind": "not-a-number" },
            "bad"
        ]
    });
    let result = parse_completion(&value, "", at(0, 0));
    assert_eq!(result.items.len(), 1);
    assert_eq!(result.items[0].label, "Good");
    assert_eq!(result.items[0].kind, None);
    assert!(!result.is_incomplete);
}

#[test]
fn typed_request_defaults_to_supersede_with_method_path_key() {
    let request = TypedRequest::new(
        "/w/Program.cs",
        "class A {}",
        3,
        LSP_METHOD_COMPLETION,
        completion_params("file:///w/Program.cs", at(0, 0), CompletionReason::Explicit),
    );
    assert_eq!(request.timeout, DEFAULT_REQUEST_TIMEOUT);
    assert!(request.supersede);
    assert_eq!(
        request.resolved_cancel_key(),
        "textDocument/completion|/w/Program.cs"
    );

    let request = request
        .with_timeout(Duration::from_millis(50))
        .with_cancel_key("completion|/w/Program.cs")
        .with_supersede(false);
    assert_eq!(request.timeout, Duration::from_millis(50));
    assert_eq!(request.resolved_cancel_key(), "completion|/w/Program.cs");
    assert!(!request.supersede);
}

#[test]
fn await_reply_returns_immediate_cancellation_disconnect_and_timeout() {
    let (sender, receiver) = mpsc::channel();
    sender
        .send(Err("C# textDocument/completion cancelled".to_string()))
        .unwrap();
    assert_eq!(
        await_reply(receiver, Duration::from_secs(1)).unwrap_err(),
        "C# textDocument/completion cancelled"
    );

    let (sender, receiver) = mpsc::channel::<Result<Value, String>>();
    drop(sender);
    assert_eq!(
        await_reply(receiver, Duration::from_secs(1)).unwrap_err(),
        "C# language service disconnected"
    );

    let (_sender, receiver) = mpsc::channel::<Result<Value, String>>();
    let error = await_reply(receiver, Duration::ZERO).unwrap_err();
    assert!(error.contains("timed out"), "unexpected error: {error}");
}

#[test]
fn completion_context_and_order_follow_the_provider() {
    let context = |reason| completion_params("file:///C.cs", at(0, 1), reason)["context"].clone();
    assert_eq!(
        context(CompletionReason::Automatic),
        json!({"triggerKind":1})
    );
    assert_eq!(
        context(CompletionReason::MemberAccess),
        json!({"triggerKind":2,"triggerCharacter":"."})
    );
    assert_eq!(
        context(CompletionReason::Incomplete),
        json!({"triggerKind":3})
    );
    let list = parse_completion(
        &json!([
            {"label":"Alpha","sortText":"02"},
            {"label":"Zeta","sortText":"01","filterText":"Beta","preselect":true}
        ]),
        "",
        at(0, 0),
    );
    assert_eq!(list.items[0].label, "Zeta");
    assert_eq!(list.items[0].filter_text.as_deref(), Some("Beta"));
    assert!(list.items[0].preselect);
}
