use std::path::Path;

use mink_lsp::csharp::code_actions::{
    CodeActionCache, CodeActionError, CodeActionItem, CodeActionKey, ResolvedCodeAction,
    caret_code_action_params, classify_resolved_action, code_action_params,
    code_action_resolve_params, diagnostics_at_caret, filter_actions, parse_code_actions,
    proposal_from_resolved_action, revalidate_code_action_proposal,
};
use mink_lsp::csharp::edits::{ProposalError, RawDocumentEdit, SnapshotMap, TextEdit};
use mink_lsp::csharp::requests::{Diagnostic, Position, Range};
use serde_json::{Value, json};

const A_URI: &str = "file:///w/A.cs";
const B_URI: &str = "file:///w/B.cs";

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

fn range_json(sl: u32, sc: u32, el: u32, ec: u32) -> Value {
    json!({
        "start": { "line": sl, "character": sc },
        "end": { "line": el, "character": ec }
    })
}

fn text_edit(sl: u32, sc: u32, el: u32, ec: u32, new_text: &str) -> TextEdit {
    TextEdit {
        range: range(sl, sc, el, ec),
        new_text: new_text.to_string(),
    }
}

fn fixtures() -> SnapshotMap {
    let mut snapshots = SnapshotMap::new();
    snapshots.insert(A_URI, 7, "using System;\n\nclass A {\n    int x;\n}\n");
    snapshots.insert(B_URI, 3, "class B { void M() { A a; } }\n");
    snapshots
}

#[test]
fn resolved_workspace_edit_converts_to_validated_proposal_with_impact() {
    let snapshots = fixtures();
    let resolved = json!({
        "title": "Rename field to value",
        "kind": "quickfix",
        "edit": {
            "documentChanges": [
                {
                    "textDocument": { "uri": A_URI, "version": 7 },
                    "edits": [{
                        "range": range_json(3, 8, 3, 9),
                        "newText": "value"
                    }]
                },
                {
                    "textDocument": { "uri": B_URI, "version": 3 },
                    "edits": [{
                        "range": range_json(0, 21, 0, 22),
                        "newText": "Alpha"
                    }]
                }
            ]
        }
    });

    assert_eq!(
        classify_resolved_action(&resolved).unwrap(),
        ResolvedCodeAction {
            title: Some("Rename field to value".to_string()),
            kind: Some("quickfix".to_string()),
            edits: vec![
                RawDocumentEdit::new(
                    A_URI,
                    Some(7),
                    vec![text_edit(3, 8, 3, 9, "value")]
                ),
                RawDocumentEdit::new(
                    B_URI,
                    Some(3),
                    vec![text_edit(0, 21, 0, 22, "Alpha")]
                ),
            ],
        }
    );

    let proposal = proposal_from_resolved_action(&resolved, &snapshots).unwrap();
    assert_eq!(proposal.documents.len(), 2);
    let a = proposal.document(A_URI).unwrap();
    assert_eq!(a.version, 7);
    assert_eq!(a.before, "using System;\n\nclass A {\n    int x;\n}\n");
    assert_eq!(a.after, "using System;\n\nclass A {\n    int value;\n}\n");
    let b = proposal.document(B_URI).unwrap();
    assert_eq!(b.version, 3);
    assert_eq!(b.before, "class B { void M() { A a; } }\n");
    assert_eq!(b.after, "class B { void M() { Alpha a; } }\n");
    // Converting never mutates the synced buffers.
    assert_eq!(snapshots.version(A_URI), Some(7));
    assert_eq!(snapshots.text(A_URI), Some("using System;\n\nclass A {\n    int x;\n}\n"));

    // A resolved action using legacy `changes` binds the current revision.
    let unversioned = json!({
        "title": "Bind to current revision",
        "edit": {
            "changes": {
                A_URI: [{
                    "range": range_json(3, 8, 3, 9),
                    "newText": "value"
                }]
            }
        }
    });
    let proposal = proposal_from_resolved_action(&unversioned, &snapshots).unwrap();
    assert_eq!(proposal.document(A_URI).unwrap().version, 7);
    assert_eq!(
        proposal.document(A_URI).unwrap().after,
        "using System;\n\nclass A {\n    int value;\n}\n"
    );
}

#[test]
fn declines_commands_and_unsupported_operations_with_typed_error() {
    let snapshots = fixtures();

    let command = json!({ "title": "Run formatter", "command": "dotnet.format" });
    let error = classify_resolved_action(&command).unwrap_err();
    assert!(
        matches!(error, CodeActionError::Unsupported { ref message }
            if message.contains("dotnet.format")
                && message.contains("operations the review cannot represent")),
        "{error:?}"
    );
    assert_eq!(
        proposal_from_resolved_action(&command, &snapshots).unwrap_err(),
        error
    );

    let unsupported_kind = json!({
        "title": "Organize imports",
        "kind": "source.organizeImports"
    });
    let error = classify_resolved_action(&unsupported_kind).unwrap_err();
    assert!(
        matches!(error, CodeActionError::Unsupported { ref message }
            if message.contains("source.organizeImports")
                && message.contains("operations the review cannot represent")),
        "{error:?}"
    );

    let resource_operation = json!({
        "title": "Create file",
        "kind": "quickfix",
        "edit": {
            "documentChanges": [
                { "kind": "create", "uri": "file:///w/New.cs" }
            ]
        }
    });
    let error = proposal_from_resolved_action(&resource_operation, &snapshots).unwrap_err();
    assert!(
        matches!(error, CodeActionError::Unsupported { ref message }
            if message.contains("create")
                && message.contains("operations the review cannot represent")),
        "{error:?}"
    );

    assert!(matches!(
        classify_resolved_action(&json!(null)).unwrap_err(),
        CodeActionError::Malformed { .. }
    ));
    assert!(matches!(
        classify_resolved_action(&json!({ "title": "Nothing" })).unwrap_err(),
        CodeActionError::Malformed { .. }
    ));
}

#[test]
fn revalidation_rejects_changes_to_any_affected_document_during_review() {
    let snapshots = fixtures();
    let resolved = json!({
        "title": "Rename across documents",
        "kind": "quickfix",
        "edit": {
            "documentChanges": [
                {
                    "textDocument": { "uri": A_URI, "version": 7 },
                    "edits": [{ "range": range_json(3, 8, 3, 9), "newText": "value" }]
                },
                {
                    "textDocument": { "uri": B_URI, "version": 3 },
                    "edits": [{ "range": range_json(0, 21, 0, 22), "newText": "Alpha" }]
                }
            ]
        }
    });
    let proposal = proposal_from_resolved_action(&resolved, &snapshots).unwrap();
    assert_eq!(revalidate_code_action_proposal(&proposal, &snapshots), Ok(()));

    let mut edited_b = fixtures();
    edited_b.insert(B_URI, 4, "class B { void M() { A a; /* edit */ } }\n");
    assert_eq!(
        revalidate_code_action_proposal(&proposal, &edited_b),
        Err(CodeActionError::Validation(ProposalError::VersionMismatch {
            uri: B_URI.to_string(),
            proposed: 3,
            current: 4,
        }))
    );

    let mut same_version_changed = fixtures();
    same_version_changed.insert(B_URI, 3, "class B { void M() { Z z; } }\n");
    assert_eq!(
        revalidate_code_action_proposal(&proposal, &same_version_changed),
        Err(CodeActionError::Validation(ProposalError::ContentChanged {
            uri: B_URI.to_string(),
            version: 3,
        }))
    );

    let mut closed_a = fixtures();
    closed_a.remove(A_URI);
    assert_eq!(
        revalidate_code_action_proposal(&proposal, &closed_a),
        Err(CodeActionError::Validation(ProposalError::DocumentNotSynced {
            uri: A_URI.to_string(),
        }))
    );

    // Nothing was applied to the original buffers.
    assert_eq!(
        snapshots.text(A_URI),
        Some("using System;\n\nclass A {\n    int x;\n}\n")
    );
}

#[test]
fn resolved_proposal_surfaces_version_and_range_validation_errors() {
    let snapshots = fixtures();

    let stale = json!({
        "title": "Stale edit",
        "kind": "quickfix",
        "edit": {
            "documentChanges": [{
                "textDocument": { "uri": A_URI, "version": 6 },
                "edits": [{ "range": range_json(3, 8, 3, 9), "newText": "value" }]
            }]
        }
    });
    assert_eq!(
        proposal_from_resolved_action(&stale, &snapshots).unwrap_err(),
        CodeActionError::Validation(ProposalError::VersionMismatch {
            uri: A_URI.to_string(),
            proposed: 6,
            current: 7,
        })
    );

    let out_of_bounds = json!({
        "title": "Bad range",
        "kind": "quickfix",
        "edit": {
            "documentChanges": [{
                "textDocument": { "uri": A_URI, "version": 7 },
                "edits": [{ "range": range_json(3, 8, 3, 40), "newText": "value" }]
            }]
        }
    });
    let error = proposal_from_resolved_action(&out_of_bounds, &snapshots).unwrap_err();
    assert!(
        matches!(
            error,
            CodeActionError::Validation(ProposalError::RangeOutOfBounds {
                edit_index: 0,
                ..
            })
        ),
        "{error:?}"
    );
}

#[test]
fn diagnostics_fingerprint_tracks_the_applicable_fix_context() {
    use mink_lsp::csharp::code_actions::diagnostics_fingerprint;
    use serde_json::json;

    let diagnostic = |code: &str, start_line: u32| Diagnostic {
        range: Range::new(
            Position::new(start_line, 4),
            Position::new(start_line, 9),
        ),
        severity: Some(2),
        code: Some(json!(code)),
        source: None,
        message: "message".to_string(),
        related_information: None,
    };

    let base = vec![diagnostic("CS0103", 2), diagnostic("CS0117", 7)];
    // Stable for the same set.
    assert_eq!(
        diagnostics_fingerprint(&base),
        diagnostics_fingerprint(&base)
    );
    // Sensitive to range, severity and code — background analysis moving a
    // diagnostic invalidates cached menus even at the same document version.
    assert_ne!(
        diagnostics_fingerprint(&base),
        diagnostics_fingerprint(&[diagnostic("CS0103", 3)])
    );
    assert_ne!(
        diagnostics_fingerprint(&base),
        diagnostics_fingerprint(&[diagnostic("CS0104", 2)])
    );
    let mut lowered = base.clone();
    lowered[0].severity = Some(1);
    assert_ne!(diagnostics_fingerprint(&base), diagnostics_fingerprint(&lowered));
    // The message alone does not change which fixes apply.
    let mut rewritten = base.clone();
    rewritten[0].message = "rewritten".to_string();
    assert_eq!(
        diagnostics_fingerprint(&base),
        diagnostics_fingerprint(&rewritten)
    );
    // An empty context differs from a caret with one diagnostic.
    assert_ne!(diagnostics_fingerprint(&[]), diagnostics_fingerprint(&base));
}

#[test]
fn rejects_partial_or_disabled_fixes_even_with_inline_edits() {
    for extra in [
        json!({"command": {"command": "run", "title": "Run"}}),
        json!({"disabled": {"reason": "unavailable"}}),
    ] {
        let mut action = extra;
        action["edit"] = json!({"changes": {}});
        assert!(matches!(
            classify_resolved_action(&action),
            Err(CodeActionError::Unsupported { .. })
        ));
    }
}

#[test]
fn cache_reuses_fingerprinted_keys_and_rejects_other_contexts() {
    use mink_lsp::csharp::code_actions::CodeActionList;

    let mut cache = CodeActionCache::new();
    let path = Path::new("/w/A.cs");
    let position = Position::new(3, 4);
    let list = CodeActionList {
        key: CodeActionKey::new(path, 7, position).with_diagnostics_fingerprint(42),
        actions: vec![CodeActionItem {
            title: "Fix".into(),
            kind: None,
            is_preferred: false,
            disabled_reason: None,
            is_command: false,
            resolve_data: None,
        }],
    };
    cache.store(list.clone());

    // The stored entry must be reachable under the exact key it was stored
    // with, including the diagnostics fingerprint the session attaches.
    assert!(cache.get(&list.key).is_some());

    // Background analysis changed the caret's diagnostics at the same
    // version: the same document, version and caret must NOT reuse the list.
    assert!(cache
        .get(&CodeActionKey::new(path, 7, position).with_diagnostics_fingerprint(43))
        .is_none());
    // A default (fingerprint 0) key is a different context as well.
    assert!(cache.get(&CodeActionKey::new(path, 7, position)).is_none());
    // A moved caret or a newer revision discards the entry.
    assert!(cache
        .get(&CodeActionKey::new(path, 7, Position::new(3, 5)).with_diagnostics_fingerprint(42))
        .is_none());
    assert!(cache
        .get(&CodeActionKey::new(path, 8, position).with_diagnostics_fingerprint(42))
        .is_none());
}

#[test]
fn flattens_roslyn_nested_quick_actions_and_flags_object_commands() {
    let path = Path::new("/w/Program.cs");
    let value = json!([
        {
            "title": "Generate variable 'UndefinedName'",
            "kind": "quickfix",
            "command": {
                "title": "Generate variable 'UndefinedName'",
                "command": "roslyn.client.nestedCodeAction",
                "arguments": [{ "CodeActionPath": ["Generate variable 'UndefinedName'"] }]
            },
            "data": {
                "CodeActionPath": ["Generate variable 'UndefinedName'"],
                "NestedCodeActions": [
                    {
                        "title": "Generate property 'UndefinedName'",
                        "kind": "quickfix",
                        "data": {
                            "CodeActionPath": [
                                "Generate variable 'UndefinedName'",
                                "Generate property 'UndefinedName'"
                            ]
                        }
                    },
                    {
                        "title": "Generate local 'UndefinedName'",
                        "kind": "quickfix",
                        "data": {
                            "CodeActionPath": [
                                "Generate variable 'UndefinedName'",
                                "Generate local 'UndefinedName'"
                            ]
                        }
                    },
                    {
                        "title": "Disabled child",
                        "kind": "quickfix",
                        "disabled": { "reason": "not here" },
                        "data": { "CodeActionPath": ["Generate variable 'UndefinedName'", "Disabled"] }
                    }
                ]
            }
        },
        {
            "title": "Fix All: Convert to top-level statements",
            "kind": "quickfix",
            "command": {
                "title": "Fix All: Convert to top-level statements",
                "command": "roslyn.client.fixAllCodeAction",
                "arguments": []
            },
            "data": {
                "CodeActionPath": ["Convert to top-level statements"],
                "FixAllFlavors": ["Document", "Project"]
            }
        }
    ]);

    let list = parse_code_actions(&value, path, 1, at(6, 30));
    assert_eq!(list.actions.len(), 4, "{:#?}", list.actions);

    let property = &list.actions[0];
    assert_eq!(
        property.title,
        "Generate variable 'UndefinedName' → Generate property 'UndefinedName'"
    );
    assert!(!property.is_command);
    assert!(!property.is_disabled());
    // The flattened payload is the resolvable child itself, not the container.
    let payload: Value = serde_json::from_str(property.resolve_data.as_deref().unwrap()).unwrap();
    assert_eq!(payload["title"], "Generate property 'UndefinedName'");
    assert!(payload.get("command").is_none());

    assert_eq!(
        list.actions[1].title,
        "Generate variable 'UndefinedName' → Generate local 'UndefinedName'"
    );
    assert!(list.actions[2].is_disabled());

    // Roslyn sends commands as objects; they must be marked unsupported.
    assert!(list.actions[3].is_command);
    assert!(list.actions[3].title.starts_with("Fix All:"));
}

#[test]
fn nested_container_with_empty_children_stays_a_command_and_is_not_resolvable() {
    let path = Path::new("/w/Program.cs");
    let list = parse_code_actions(
        &json!([{
            "title": "Empty container",
            "kind": "quickfix",
            "command": { "command": "roslyn.client.nestedCodeAction", "title": "Empty" },
            "data": { "NestedCodeActions": [] }
        }]),
        path,
        1,
        at(0, 0),
    );
    assert_eq!(list.actions.len(), 1);
    assert!(list.actions[0].is_command);
}
