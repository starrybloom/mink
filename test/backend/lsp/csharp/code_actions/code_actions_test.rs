use std::path::Path;

use mink_lsp::csharp::code_actions::{
    CodeActionCache, CodeActionError, CodeActionItem, CodeActionKey, caret_code_action_params,
    code_action_params, code_action_resolve_params, diagnostics_at_caret, filter_actions,
    parse_code_actions,
};
use mink_lsp::csharp::requests::{Diagnostic, Position, Range};
use serde_json::{Value, json};

fn at(line: u32, character: u32) -> Position {
    Position::new(line, character)
}

fn range(sl: u32, sc: u32, el: u32, ec: u32) -> Range {
    Range::new(at(sl, sc), at(el, ec))
}

fn diagnostic(sl: u32, sc: u32, el: u32, ec: u32, message: &str) -> Diagnostic {
    Diagnostic {
        range: range(sl, sc, el, ec),
        severity: Some(1),
        code: Some(json!("CS0103")),
        source: Some("roslyn".to_string()),
        message: message.to_string(),
        related_information: None,
    }
}

#[test]
fn caret_params_include_caret_range_and_only_intersecting_diagnostics() {
    let stored = vec![
        diagnostic(2, 4, 2, 8, "inside"),
        diagnostic(1, 0, 1, 3, "before"),
        diagnostic(3, 0, 3, 4, "after"),
        diagnostic(2, 8, 2, 12, "touches-end"),
    ];

    let at_caret = diagnostics_at_caret(&stored, at(2, 6));
    assert_eq!(
        at_caret
            .iter()
            .map(|item| item.message.as_str())
            .collect::<Vec<_>>(),
        vec!["inside"]
    );
    // The caret at a diagnostic boundary intersects it, including the end.
    assert_eq!(
        diagnostics_at_caret(&stored, at(2, 4))
            .iter()
            .map(|item| item.message.as_str())
            .collect::<Vec<_>>(),
        vec!["inside"]
    );
    assert_eq!(
        diagnostics_at_caret(&stored, at(2, 8))
            .iter()
            .map(|item| item.message.as_str())
            .collect::<Vec<_>>(),
        vec!["inside", "touches-end"]
    );
    assert!(diagnostics_at_caret(&stored, at(2, 0)).is_empty());

    let uri = "file:///w/A.cs";
    let params = caret_code_action_params(uri, at(2, 6), &stored);
    assert_eq!(params["textDocument"]["uri"], uri);
    assert_eq!(
        params["range"],
        json!({
            "start": { "line": 2, "character": 6 },
            "end": { "line": 2, "character": 6 }
        })
    );
    let diagnostics = params["context"]["diagnostics"].as_array().unwrap();
    assert_eq!(diagnostics.len(), 1);
    assert_eq!(diagnostics[0]["message"], "inside");
    assert_eq!(diagnostics[0]["code"], "CS0103");
    assert_eq!(diagnostics[0]["severity"], 1);
    assert_eq!(diagnostics[0]["source"], "roslyn");
    assert_eq!(
        diagnostics[0]["range"]["start"],
        json!({ "line": 2, "character": 4 })
    );

    // The stored diagnostics are never mutated by filtering or serialization.
    assert_eq!(stored.len(), 4);

    let direct = code_action_params(uri, range(2, 4, 2, 6), &stored[..1]);
    assert_eq!(direct["range"]["start"]["character"], 4);
    assert_eq!(direct["range"]["end"]["character"], 6);
    assert_eq!(direct["context"]["diagnostics"].as_array().unwrap().len(), 1);
}

#[test]
fn resolve_params_are_the_selected_action_payload() {
    let action = json!({
        "title": "Add using System;",
        "kind": "quickfix",
        "data": { "provider": "using" }
    });
    assert_eq!(code_action_resolve_params(&action), action);
}

#[test]
fn parses_code_actions_and_commands_with_title_kind_and_disabled_state() {
    let path = Path::new("/w/A.cs");
    let value = json!([
        {
            "title": "Add using System;",
            "kind": "quickfix",
            "isPreferred": true,
            "edit": { "changes": {} },
            "data": { "provider": "using" }
        },
        {
            "title": "Run formatter",
            "command": "dotnet.format",
            "arguments": [1]
        },
        {
            "title": "Disabled fix",
            "kind": "quickfix",
            "disabled": { "reason": "No matching symbol" }
        },
        {
            "title": "Resolve me",
            "data": { "fix": "y" }
        },
        { "kind": "quickfix" },
        null
    ]);

    let list = parse_code_actions(&value, path, 4, at(2, 6));
    assert_eq!(list.key, CodeActionKey::new(path, 4, at(2, 6)));
    assert_eq!(list.actions.len(), 4);
    assert!(list.has_relevant_actions());

    let add_using = &list.actions[0];
    assert_eq!(add_using.title, "Add using System;");
    assert_eq!(add_using.kind.as_deref(), Some("quickfix"));
    assert!(add_using.is_preferred);
    assert!(!add_using.is_disabled());
    assert_eq!(add_using.disabled_reason, None);
    assert!(!add_using.is_command);
    let payload = add_using.resolve_payload().unwrap();
    assert_eq!(payload["data"]["provider"], "using");
    assert_eq!(payload["title"], "Add using System;");

    let command = &list.actions[1];
    assert!(command.is_command);
    assert_eq!(command.kind, None);
    assert!(!command.is_preferred);
    assert_eq!(
        command.resolve_payload().unwrap()["command"],
        "dotnet.format"
    );

    let disabled = &list.actions[2];
    assert_eq!(disabled.disabled_reason.as_deref(), Some("No matching symbol"));
    assert!(disabled.is_disabled());

    let resolve_me = &list.actions[3];
    assert_eq!(resolve_me.kind, None);
    assert!(!resolve_me.is_command);

    let manual = CodeActionItem {
        title: "No payload".to_string(),
        kind: None,
        is_preferred: false,
        disabled_reason: None,
        is_command: false,
        resolve_data: None,
    };
    assert!(matches!(
        manual.resolve_payload().unwrap_err(),
        CodeActionError::Malformed { .. }
    ));
}

#[test]
fn exposes_relevance_for_enabled_actions_only() {
    let path = Path::new("/w/A.cs");
    let disabled_only = parse_code_actions(
        &json!([
            { "title": "Disabled", "kind": "quickfix", "disabled": { "reason": "n/a" } }
        ]),
        path,
        1,
        at(0, 0),
    );
    assert!(!disabled_only.has_relevant_actions());
    assert_eq!(disabled_only.actions.len(), 1);

    let empty = parse_code_actions(&json!(null), path, 1, at(0, 0));
    assert!(empty.actions.is_empty());
    assert!(!empty.has_relevant_actions());

    let malformed = parse_code_actions(&json!({ "not": "an array" }), path, 1, at(0, 0));
    assert!(malformed.actions.is_empty());
}

#[test]
fn title_filtering_is_case_insensitive_and_does_not_mutate_actions() {
    let path = Path::new("/w/A.cs");
    let list = parse_code_actions(
        &json!([
            { "title": "Add using System;", "kind": "quickfix" },
            { "title": "Extract method", "kind": "refactor.extract" },
            { "title": "Rename naïve symbol", "kind": "refactor.rename" },
            { "title": "Remove unused", "kind": "quickfix", "disabled": { "reason": "none" } }
        ]),
        path,
        2,
        at(1, 0),
    );
    let titles_before: Vec<String> = list.actions.iter().map(|item| item.title.clone()).collect();

    let titles = |items: Vec<&CodeActionItem>| -> Vec<String> {
        items.into_iter().map(|item| item.title.clone()).collect()
    };
    assert_eq!(
        titles(list.filter("USING")),
        vec!["Add using System;"]
    );
    assert_eq!(
        titles(list.filter("NAÏVE")),
        vec!["Rename naïve symbol"]
    );
    assert_eq!(titles(list.filter("e")).len(), 4);
    assert!(titles(list.filter("zzz")).is_empty());
    assert_eq!(titles(list.filter("   ")).len(), 4);
    assert_eq!(
        titles(filter_actions(&list.actions, "remove")),
        vec!["Remove unused"]
    );

    let titles_after: Vec<String> = list.actions.iter().map(|item| item.title.clone()).collect();
    assert_eq!(titles_before, titles_after);
}

#[test]
fn results_are_keyed_by_path_version_and_position_and_stale_results_are_discarded() {
    let path = Path::new("/w/A.cs");
    let result_at = |position: Position, title: &str| {
        parse_code_actions(&json!([{ "title": title }]), path, 4, position)
    };
    let key = CodeActionKey::new(path, 4, at(2, 6));

    let mut cache = CodeActionCache::default();
    cache.store(result_at(at(2, 6), "Fix"));

    assert_eq!(cache.get(&key).unwrap().actions[0].title, "Fix");
    assert_eq!(
        cache.get_at(path, 4, at(2, 6)).unwrap().actions[0].title,
        "Fix"
    );
    // A caret move, version change, or different document never returns the old result.
    assert!(cache.get_at(path, 4, at(2, 7)).is_none());
    assert!(cache.get_at(path, 5, at(2, 6)).is_none());
    assert!(cache.get_at(Path::new("/w/B.cs"), 4, at(2, 6)).is_none());

    // Taking with a newer caret discards the stale entry instead of returning it.
    assert!(
        cache
            .take(&CodeActionKey::new(path, 4, at(2, 7)))
            .is_none()
    );
    assert!(cache.get(&key).is_none());

    cache.store(result_at(at(2, 6), "Fix"));
    assert!(!cache.invalidate_version(path, 4));
    assert!(cache.get(&key).is_some());
    assert!(cache.invalidate_version(path, 5));
    assert!(cache.get_at(path, 4, at(2, 6)).is_none());

    cache.store(result_at(at(2, 6), "Fix"));
    assert!(cache.invalidate(path));
    assert!(cache.get(&key).is_none());
    assert!(!cache.invalidate(path));

    cache.store(result_at(at(2, 6), "Fix"));
    assert_eq!(cache.take(&key).unwrap().actions[0].title, "Fix");
    assert!(cache.get(&key).is_none());

    cache.store(result_at(at(1, 0), "Old"));
    cache.store(result_at(at(2, 0), "New"));
    assert!(cache.get_at(path, 4, at(1, 0)).is_none());
    assert_eq!(
        cache.get_at(path, 4, at(2, 0)).unwrap().actions[0].title,
        "New"
    );

    cache.clear();
    assert!(cache.get_at(path, 4, at(2, 0)).is_none());
}

#[test]
fn parsed_actions_keep_the_full_payload_for_resolution() {
    let path = Path::new("/w/A.cs");
    let original: Value = json!([{
        "title": "Add using System;",
        "kind": "quickfix",
        "data": { "roslyn": { "fixId": "using" } }
    }]);
    let list = parse_code_actions(&original, path, 1, at(0, 0));
    let payload = list.actions[0].resolve_payload().unwrap();
    assert_eq!(payload, original[0]);
}
