use mink_lsp::csharp::capabilities::{
    LSP_METHOD_COMPLETION, LSP_METHOD_COMPLETION_RESOLVE, LSP_METHOD_DEFINITION,
    LSP_METHOD_DIAGNOSTIC, LSP_METHOD_DID_CHANGE, LSP_METHOD_DID_CLOSE, LSP_METHOD_DID_OPEN,
    LSP_METHOD_HOVER, LSP_METHOD_PUBLISH_DIAGNOSTICS, MAX_PENDING_REQUESTS,
};
use mink_lsp::csharp::protocol::Message;
use mink_lsp::csharp::requests::{Position, file_uri, position};
use mink_lsp::csharp::session::{
    LanguageSession, RequestSpec, SessionNotification, TextSync, cancel_request_message,
    replay_open_buffers, result_is_stale,
};
use serde_json::{Value, json};
use std::path::{Path, PathBuf};
use std::sync::mpsc;
use std::time::{Duration, Instant};

fn notify_method(msg: &Message) -> &str {
    match msg {
        Message::Notification { method, .. } => method,
        other => panic!("expected notification, got {other:?}"),
    }
}

fn params_of(msg: &Message) -> &Value {
    match msg {
        Message::Notification { params, .. } => params,
        other => panic!("expected notification, got {other:?}"),
    }
}

fn capabilities_json() -> Value {
    json!({
        "capabilities": {
            "positionEncoding": "utf-16",
            "textDocumentSync": 2,
            "completionProvider": {
                "triggerCharacters": [".", "<"],
                "resolveProvider": true,
                "allCommitCharacters": [";"]
            },
            "hoverProvider": true,
            "definitionProvider": true,
            "implementationProvider": true,
            "typeDefinitionProvider": true,
            "referencesProvider": true,
            "signatureHelpProvider": {
                "triggerCharacters": ["(", ","],
                "retriggerCharacters": [","]
            }
        }
    })
}

fn request_spec(
    path: &str,
    text: &str,
    version: i64,
    method: &str,
    timeout: Duration,
) -> (RequestSpec, mpsc::Receiver<Result<Value, String>>) {
    let (reply, response) = mpsc::channel();
    (
        RequestSpec {
            path: PathBuf::from(path),
            text: text.into(),
            version,
            method: method.into(),
            params: json!({ "position": { "line": 0, "character": 0 } }),
            timeout,
            cancel_key: None,
            supersede: true,
            reply,
        },
        response,
    )
}

fn request_id(message: &Message) -> Option<i64> {
    match message {
        Message::Request { id, .. } => Some(*id),
        _ => None,
    }
}

fn last_request_id(messages: &[Message]) -> i64 {
    messages.iter().find_map(request_id).expect("request id")
}

fn diagnostic_pull_spec(
    path: &str,
    text: &str,
    version: i64,
) -> (RequestSpec, mpsc::Receiver<Result<Value, String>>) {
    let (reply, response) = mpsc::channel();
    (
        RequestSpec {
            path: PathBuf::from(path),
            text: text.into(),
            version,
            method: LSP_METHOD_DIAGNOSTIC.to_string(),
            params: json!({}),
            timeout: Duration::from_secs(10),
            cancel_key: Some(format!("diagnostics:{path}")),
            supersede: true,
            reply,
        },
        response,
    )
}

#[test]
fn full_text_sync_opens_changes_and_coalesces() {
    let mut sync = TextSync::new("file:///a.cs");
    let open = sync.open("class A {}\n");
    assert_eq!(notify_method(&open), LSP_METHOD_DID_OPEN);
    assert_eq!(params_of(&open)["textDocument"]["version"], 1);
    assert_eq!(params_of(&open)["textDocument"]["text"], "class A {}\n");

    // Two edits coalesce into one flush with the latest text and version.
    sync.change("class A {\n");
    sync.change("class A { int x; }\n");
    assert_eq!(sync.version(), 3);
    let flush = sync.flush().expect("pending change must flush");
    assert_eq!(notify_method(&flush), LSP_METHOD_DID_CHANGE);
    assert_eq!(params_of(&flush)["textDocument"]["version"], 3);
    assert_eq!(
        params_of(&flush)["contentChanges"][0]["text"],
        "class A { int x; }\n"
    );
    assert!(sync.flush().is_none(), "flush clears the pending edit");
}

#[test]
fn incremental_text_sync_coalesces_into_one_range() {
    let mut sync = TextSync::with_incremental("file:///a.cs", true);
    sync.open("class A {}\n");
    sync.change("class A { \n");
    sync.change("class A { int x; }\n");
    let flush = sync.flush().expect("pending change must flush");
    assert_eq!(notify_method(&flush), LSP_METHOD_DID_CHANGE);
    assert_eq!(params_of(&flush)["textDocument"]["version"], 3);
    let change = &params_of(&flush)["contentChanges"][0];
    assert_eq!(
        change["range"]["start"],
        json!({ "line": 0, "character": 9 })
    );
    assert_eq!(change["range"]["end"], json!({ "line": 0, "character": 9 }));
    assert_eq!(change["text"], " int x; ");

    // A no-op text change after a version bump emits nothing.
    sync.change("class A { int x; }\n");
    assert!(sync.flush().is_none());
    assert_eq!(sync.version(), 4);
}

#[test]
fn close_notifies_without_orphaned_changes() {
    let mut sync = TextSync::new("file:///a.cs");
    sync.open("x");
    sync.change("y");
    let close = sync.close();
    assert_eq!(notify_method(&close), LSP_METHOD_DID_CLOSE);
    assert!(!sync.is_open());
    assert!(sync.flush().is_none(), "close drops unflushed edits");
}

#[test]
fn language_session_emits_incremental_did_change_frames() {
    let mut session = LanguageSession::new();
    session
        .set_capabilities(json!({
            "capabilities": {
                "positionEncoding": "utf-16",
                "textDocumentSync": 2
            }
        }))
        .unwrap();
    assert!(
        session
            .capabilities()
            .is_some_and(|capabilities| capabilities.incremental_sync)
    );
    session.sync(Path::new("/w/a.cs"), "class A {}", 1);
    let messages = session.sync(Path::new("/w/a.cs"), "class AB {}", 2);
    assert_eq!(messages.len(), 1);
    match &messages[0] {
        Message::Notification { method, params } => {
            assert_eq!(method, LSP_METHOD_DID_CHANGE);
            assert_eq!(params["textDocument"]["version"], 2);
            assert_eq!(params["contentChanges"].as_array().unwrap().len(), 1);
            assert_eq!(
                params["contentChanges"][0]["range"]["start"],
                json!({ "line": 0, "character": 7 })
            );
            assert_eq!(
                params["contentChanges"][0]["range"]["end"],
                json!({ "line": 0, "character": 7 })
            );
            assert_eq!(params["contentChanges"][0]["text"], "B");
        }
        other => panic!("expected didChange, got {other:?}"),
    }
    assert!(
        session
            .sync(Path::new("/w/a.cs"), "class AB {}", 3)
            .is_empty()
    );
}

#[test]
fn language_session_falls_back_to_full_text_sync() {
    let mut session = LanguageSession::new();
    session
        .set_capabilities(json!({ "capabilities": { "positionEncoding": "utf-16" } }))
        .unwrap();
    session.sync(Path::new("/w/a.cs"), "class A {}", 1);
    let messages = session.sync(Path::new("/w/a.cs"), "class B {}", 2);
    match &messages[0] {
        Message::Notification { method, params } => {
            assert_eq!(method, LSP_METHOD_DID_CHANGE);
            assert!(params["contentChanges"][0].get("range").is_none());
            assert_eq!(params["contentChanges"][0]["text"], "class B {}");
        }
        other => panic!("expected didChange, got {other:?}"),
    }
}

#[test]
fn dynamic_registration_markers_flip_session_capabilities() {
    let mut session = LanguageSession::new();
    session
        .set_capabilities(json!({ "capabilities": { "positionEncoding": "utf-16" } }))
        .unwrap();
    assert!(!session.capabilities().unwrap().pull_diagnostics);
    assert!(!session.capabilities().unwrap().incremental_sync);
    session.enable_pull_diagnostics();
    session.set_incremental_sync(true);
    assert!(session.capabilities().unwrap().pull_diagnostics);
    assert!(session.capabilities().unwrap().incremental_sync);
}

#[test]
fn fake_server_responses_correlate_out_of_order() {
    let mut session = LanguageSession::new();
    session.set_capabilities(capabilities_json()).unwrap();
    let now = Instant::now();
    let (hover, hover_reply) = request_spec(
        "/w/a.cs",
        "class A { A? x; }",
        1,
        LSP_METHOD_HOVER,
        Duration::from_secs(1),
    );
    let hover_out = session.submit(hover, now);
    let hover_id = last_request_id(&hover_out);
    let (definition, definition_reply) = request_spec(
        "/w/a.cs",
        "class A { A? x; }",
        1,
        LSP_METHOD_DEFINITION,
        Duration::from_secs(1),
    );
    let definition_out = session.submit(definition, now);
    let definition_id = last_request_id(&definition_out);
    assert_ne!(hover_id, definition_id);

    assert!(session.complete(definition_id, Ok(json!("definition"))));
    assert_eq!(
        definition_reply.recv().unwrap().unwrap(),
        json!("definition")
    );
    assert!(session.complete(hover_id, Ok(json!("hover"))));
    assert_eq!(hover_reply.recv().unwrap().unwrap(), json!("hover"));
}

#[test]
fn readiness_requires_usable_current_semantics_and_never_accepts_retired_requests() {
    let mut session = LanguageSession::new();
    session.set_capabilities(capabilities_json()).unwrap();
    let (spec, _reply) = request_spec(
        "/w/a.cs",
        "class A {}",
        1,
        LSP_METHOD_COMPLETION,
        Duration::from_secs(5),
    );
    let out = session.submit(spec, Instant::now());
    let id = last_request_id(&out);
    let result = json!({"items": [{"label": "A"}]});
    assert!(session.semantic_response(id, &Value::Null).is_none());
    assert!(
        session
            .semantic_response(id, &json!({"items": []}))
            .is_none()
    );
    assert_eq!(
        session.semantic_response(id, &result),
        Some((PathBuf::from("/w/a.cs"), 1, LSP_METHOD_COMPLETION.into()))
    );
    session.record_sync(Path::new("/w/a.cs"), "class A { int x; }", 2);
    assert!(session.semantic_response(id, &result).is_none());
    session.close(Path::new("/w/a.cs"));
    assert!(session.semantic_response(id, &result).is_none());
    let (spec, _reply) = request_spec(
        "/w/a.cs",
        "class A {}",
        3,
        LSP_METHOD_COMPLETION,
        Duration::from_secs(5),
    );
    let out = session.submit(spec, Instant::now());
    let id = last_request_id(&out);
    session.expire(Instant::now() + Duration::from_secs(6));
    assert!(session.semantic_response(id, &result).is_none());
    session.begin_restart();
    assert!(session.semantic_response(id, &result).is_none());
}

#[test]
fn completion_resolve_keeps_the_item_as_the_request_params() {
    let mut session = LanguageSession::new();
    session.set_capabilities(capabilities_json()).unwrap();
    let (mut resolve, reply) = request_spec(
        "/w/a.cs",
        "class A {}",
        1,
        LSP_METHOD_COMPLETION_RESOLVE,
        Duration::from_secs(1),
    );
    resolve.params = json!({ "label": "CreateGreeting", "data": 7 });
    resolve.supersede = false;
    let out = session.submit(resolve, Instant::now());
    let params = out
        .iter()
        .find_map(|message| match message {
            Message::Request { params, .. } => Some(params),
            _ => None,
        })
        .unwrap();
    assert_eq!(params["label"], "CreateGreeting");
    assert_eq!(params["data"], 7);
    assert!(params.get("textDocument").is_none());
    session.disconnect("done");
    assert!(reply.recv().unwrap().is_err());
}

#[test]
fn notifications_are_processed_while_a_request_is_pending() {
    let mut session = LanguageSession::new();
    session.set_capabilities(capabilities_json()).unwrap();
    let text = "class A { int x; }";
    let (request, reply) =
        request_spec("/w/a.cs", text, 1, LSP_METHOD_HOVER, Duration::from_secs(1));
    let out = session.submit(request, Instant::now());
    let id = last_request_id(&out);

    let notification = session
        .notification(
            LSP_METHOD_PUBLISH_DIAGNOSTICS,
            &json!({
                "uri": file_uri(Path::new("/w/a.cs")),
                "version": 1,
                "diagnostics": [{
                    "range": {"start": {"line": 0, "character": 10}, "end": {"line": 0, "character": 11}},
                    "severity": 2,
                    "message": "unused"
                }]
            }),
        )
        .expect("diagnostics process while the hover is pending");
    match notification {
        SessionNotification::Diagnostics {
            path,
            version,
            diagnostics,
        } => {
            assert_eq!(path, PathBuf::from("/w/a.cs"));
            assert_eq!(version, Some(1));
            assert_eq!(diagnostics.len(), 1);
            assert_eq!(diagnostics[0].severity, Some(2));
        }
    }

    session.complete(id, Ok(json!("hover")));
    assert_eq!(reply.recv().unwrap().unwrap(), json!("hover"));
}

#[test]
fn stale_publish_diagnostics_are_rejected() {
    let mut session = LanguageSession::new();
    session.set_capabilities(capabilities_json()).unwrap();
    session.sync(Path::new("/w/a.cs"), "class A { int x; }", 2);
    assert!(
        session
            .notification(
                LSP_METHOD_PUBLISH_DIAGNOSTICS,
                &json!({
                    "uri": file_uri(Path::new("/w/a.cs")),
                    "version": 1,
                    "diagnostics": []
                })
            )
            .is_none(),
        "older version must be dropped"
    );
    assert!(
        session
            .notification(
                LSP_METHOD_PUBLISH_DIAGNOSTICS,
                &json!({
                    "uri": file_uri(Path::new("/w/closed.cs")),
                    "version": 1,
                    "diagnostics": []
                })
            )
            .is_none(),
        "unopened document must be dropped"
    );
}

#[test]
fn slow_requests_expire_with_cancel_and_late_replies_are_dropped() {
    let mut session = LanguageSession::new();
    session.set_capabilities(capabilities_json()).unwrap();
    let now = Instant::now();
    let (request, reply) = request_spec(
        "/w/a.cs",
        "class A {}",
        1,
        LSP_METHOD_HOVER,
        Duration::from_millis(5),
    );
    let out = session.submit(request, now);
    let id = last_request_id(&out);

    let cancelled = session.expire(now + Duration::from_millis(10));
    assert_eq!(cancelled.len(), 1);
    assert_eq!(cancelled[0], cancel_request_message(id));
    let error = reply.recv().unwrap().unwrap_err();
    assert!(error.contains("timed out"), "{error}");

    assert!(!session.complete(id, Ok(json!("late success"))));
    assert!(!session.complete(id, Err("late error".into())));
    assert!(reply.try_recv().is_err(), "no second reply");
}

#[test]
fn superseded_requests_are_cancelled_before_the_new_request() {
    let mut session = LanguageSession::new();
    session.set_capabilities(capabilities_json()).unwrap();
    let now = Instant::now();
    let (first, first_reply) = request_spec(
        "/w/a.cs",
        "class A {}",
        1,
        LSP_METHOD_COMPLETION,
        Duration::from_secs(1),
    );
    let first_out = session.submit(first, now);
    let first_id = last_request_id(&first_out);

    let (second, second_reply) = request_spec(
        "/w/a.cs",
        "class A {}",
        1,
        LSP_METHOD_COMPLETION,
        Duration::from_secs(1),
    );
    let second_out = session.submit(second, now);
    let second_id = last_request_id(&second_out);
    assert!(second_out.contains(&cancel_request_message(first_id)));
    let error = first_reply.recv().unwrap().unwrap_err();
    assert!(error.contains("superseded"), "{error}");

    assert!(session.complete(second_id, Ok(json!(["new"]))));
    assert_eq!(second_reply.recv().unwrap().unwrap(), json!(["new"]));
    assert!(!session.complete(first_id, Ok(json!(["late"]))));
}

#[test]
fn stale_success_is_rejected_after_document_version_advances() {
    let mut session = LanguageSession::new();
    session.set_capabilities(capabilities_json()).unwrap();
    let text = "class A {}";
    let (request, reply) =
        request_spec("/w/a.cs", text, 1, LSP_METHOD_HOVER, Duration::from_secs(1));
    let id = last_request_id(&session.submit(request, Instant::now()));
    session.sync(Path::new("/w/a.cs"), "class A { int x; }", 2);

    assert!(session.complete(id, Ok(json!("stale"))));
    let error = reply.recv().unwrap().unwrap_err();
    assert!(error.contains("Stale"), "{error}");
}

#[test]
fn document_close_cancels_requests_and_reopens_with_current_version() {
    let mut session = LanguageSession::new();
    session.set_capabilities(capabilities_json()).unwrap();
    let (request, reply) = request_spec(
        "/w/a.cs",
        "class A {}",
        2,
        LSP_METHOD_DEFINITION,
        Duration::from_secs(1),
    );
    let id = last_request_id(&session.submit(request, Instant::now()));

    let closed = session.close(Path::new("/w/a.cs"));
    assert!(
        closed.iter().any(|message| {
            message
                == &Message::Notification {
                    method: LSP_METHOD_DID_CLOSE.into(),
                    params: json!({ "textDocument": { "uri": file_uri(Path::new("/w/a.cs")) } }),
                }
        }),
        "{closed:?}"
    );
    assert!(closed.contains(&cancel_request_message(id)));
    assert!(reply.recv().unwrap().is_err());
    assert!(!session.complete(id, Ok(json!("late"))));

    let (reopen, _reopen_reply) = request_spec(
        "/w/a.cs",
        "class A { int y; }",
        5,
        LSP_METHOD_HOVER,
        Duration::from_secs(1),
    );
    let out = session.submit(reopen, Instant::now());
    match &out[0] {
        Message::Notification { method, params } => {
            assert_eq!(method, LSP_METHOD_DID_OPEN);
            assert_eq!(params["textDocument"]["version"], 5);
        }
        other => panic!("expected didOpen, got {other:?}"),
    }
}

#[test]
fn restart_replays_only_open_documents_at_latest_versions() {
    let mut session = LanguageSession::new();
    session.set_capabilities(capabilities_json()).unwrap();
    session.sync(Path::new("/w/a.cs"), "class A {}", 2);
    session.sync(Path::new("/w/b.cs"), "class B {}", 5);
    let (request, reply) = request_spec(
        "/w/a.cs",
        "class A {}",
        2,
        LSP_METHOD_HOVER,
        Duration::from_secs(1),
    );
    let id = last_request_id(&session.submit(request, Instant::now()));

    let stale_generation = session.generation();
    let cancelled = session.begin_restart();
    assert!(cancelled.contains(&cancel_request_message(id)));
    assert!(reply.recv().unwrap().is_err());
    assert_ne!(session.generation(), stale_generation);
    assert!(!session.complete(id, Ok(json!("old process"))));

    // An edit during restart is retained by the record and replayed later.
    session.record_sync(Path::new("/w/a.cs"), "class A { int x; }", 3);
    session.record_close(Path::new("/w/b.cs"));

    let replay = session.replay_open_documents();
    assert_eq!(replay.len(), 1, "{replay:?}");
    match &replay[0] {
        Message::Notification { method, params } => {
            assert_eq!(method, LSP_METHOD_DID_OPEN);
            assert_eq!(
                params["textDocument"]["uri"],
                file_uri(Path::new("/w/a.cs"))
            );
            assert_eq!(params["textDocument"]["version"], 3);
            assert_eq!(params["textDocument"]["text"], "class A { int x; }");
        }
        other => panic!("expected didOpen, got {other:?}"),
    }
}

#[test]
fn restart_replays_open_buffers_from_memory_at_latest_versions() {
    let buffers = vec![
        ("file:///a.cs".to_string(), 4, "class A {}\n".to_string()),
        ("file:///b.cs".to_string(), 9, "class B {}\n".to_string()),
    ];
    let replay = replay_open_buffers(&buffers);
    assert_eq!(replay.len(), 2);
    assert_eq!(params_of(&replay[0])["textDocument"]["uri"], "file:///a.cs");
    assert_eq!(params_of(&replay[0])["textDocument"]["version"], 4);
    assert_eq!(params_of(&replay[1])["textDocument"]["version"], 9);
}

#[test]
fn stale_results_are_rejected_by_version_and_generation() {
    assert!(result_is_stale(Some(2), 3, 1, 1));
    assert!(!result_is_stale(Some(3), 3, 1, 1));
    assert!(result_is_stale(None, 1, 1, 2));
    assert!(!result_is_stale(None, 1, 1, 1));
}

#[test]
fn workspace_change_resolves_pending_work_and_drops_document_records() {
    let mut session = LanguageSession::new();
    session.set_capabilities(capabilities_json()).unwrap();
    let (request, reply) = request_spec(
        "/w/a.cs",
        "class A {}",
        1,
        LSP_METHOD_HOVER,
        Duration::from_secs(1),
    );
    let id = last_request_id(&session.submit(request, Instant::now()));
    let old_generation = session.generation();

    let out = session.workspace_changed();
    assert!(out.contains(&cancel_request_message(id)));
    assert!(out.iter().any(|message| matches!(
        message,
        Message::Notification { method, .. } if method == LSP_METHOD_DID_CLOSE
    )));
    assert!(reply.recv().unwrap().is_err());
    assert!(session.documents().is_empty());
    assert_ne!(session.generation(), old_generation);
    assert!(!session.complete(id, Ok(json!("old workspace"))));
    assert!(session.replay_open_documents().is_empty());
}

#[test]
fn pending_registry_is_bounded() {
    let mut session = LanguageSession::new();
    session.set_capabilities(capabilities_json()).unwrap();
    let now = Instant::now();
    for index in 0..MAX_PENDING_REQUESTS {
        let (request, _reply) = request_spec(
            "/w/a.cs",
            "class A {}",
            1,
            &format!("test/{index}"),
            Duration::from_secs(1),
        );
        session.submit(request, now);
    }
    let (over_limit, reply) = request_spec(
        "/w/a.cs",
        "class A {}",
        1,
        "test/over-limit",
        Duration::from_secs(1),
    );
    let out = session.submit(over_limit, now);
    assert!(out.is_empty());
    let error = reply.recv().unwrap().unwrap_err();
    assert!(error.contains("full"), "{error}");
}

#[test]
fn completion_group_supersedes_older_resolve_requests() {
    let mut session = LanguageSession::new();
    session.set_capabilities(capabilities_json()).unwrap();
    let now = Instant::now();
    let group = Some("completion:/w/a.cs".to_string());
    let (mut resolve, resolve_reply) = request_spec(
        "/w/a.cs",
        "class A {}",
        1,
        LSP_METHOD_COMPLETION_RESOLVE,
        Duration::from_secs(1),
    );
    resolve.cancel_key = group.clone();
    resolve.supersede = false;
    let resolve_id = last_request_id(&session.submit(resolve, now));

    // Sibling resolves run in parallel; they do not cancel each other.
    let (mut sibling, sibling_reply) = request_spec(
        "/w/a.cs",
        "class A {}",
        1,
        LSP_METHOD_COMPLETION_RESOLVE,
        Duration::from_secs(1),
    );
    sibling.cancel_key = group.clone();
    sibling.supersede = false;
    let sibling_id = last_request_id(&session.submit(sibling, now));
    assert!(session.complete(resolve_id, Ok(json!({"label":"A"}))));
    assert_eq!(resolve_reply.recv().unwrap().unwrap(), json!({"label":"A"}));
    assert!(session.complete(sibling_id, Ok(json!({"label":"B"}))));
    assert_eq!(sibling_reply.recv().unwrap().unwrap(), json!({"label":"B"}));

    // A newer completion replaces the whole completion workflow, including
    // a still-pending resolve from the old list.
    let (mut pending_resolve, pending_reply) = request_spec(
        "/w/a.cs",
        "class A {}",
        1,
        LSP_METHOD_COMPLETION_RESOLVE,
        Duration::from_secs(1),
    );
    pending_resolve.cancel_key = group.clone();
    pending_resolve.supersede = false;
    let pending_id = last_request_id(&session.submit(pending_resolve, now));

    let (mut completion, completion_reply) = request_spec(
        "/w/a.cs",
        "class A {}",
        1,
        LSP_METHOD_COMPLETION,
        Duration::from_secs(1),
    );
    completion.cancel_key = group;
    let completion_out = session.submit(completion, now);
    let completion_id = last_request_id(&completion_out);
    assert!(completion_out.contains(&cancel_request_message(pending_id)));
    assert!(
        pending_reply
            .recv()
            .unwrap()
            .unwrap_err()
            .contains("superseded")
    );
    assert!(session.complete(completion_id, Ok(json!({"items":[]}))));
    assert_eq!(
        completion_reply.recv().unwrap().unwrap(),
        json!({"items":[]})
    );
}

#[test]
fn pull_diagnostics_full_reports_publish_primary_and_related_documents() {
    let mut session = LanguageSession::new();
    session.set_capabilities(capabilities_json()).unwrap();
    session.sync(Path::new("/w/a.cs"), "class A {}", 1);
    session.sync(Path::new("/w/b.cs"), "class B {}", 1);
    let (pull, _reply) = diagnostic_pull_spec("/w/a.cs", "class A {}", 1);
    let out = session.submit(pull, Instant::now());
    let id = last_request_id(&out);
    let wire = out
        .iter()
        .find_map(|message| match message {
            Message::Request { params, .. } => Some(params),
            _ => None,
        })
        .unwrap();
    assert!(wire.get("previousResultId").is_none());
    assert_eq!(wire["textDocument"]["uri"], file_uri(Path::new("/w/a.cs")));

    let report = json!({
        "kind": "full",
        "resultId": "r1",
        "items": [{
            "range": {"start": {"line": 0, "character": 0}, "end": {"line": 0, "character": 1}},
            "severity": 1,
            "message": "boom"
        }],
        "relatedDocuments": {
            "file:///w/b.cs": {
                "kind": "full",
                "resultId": "r2",
                "items": [{
                    "range": {"start": {"line": 0, "character": 2}, "end": {"line": 0, "character": 3}},
                    "severity": 2,
                    "message": "warn"
                }]
            }
        }
    });
    let answer = session
        .take_diagnostic_pull(id, &report)
        .expect("live pull");
    assert_eq!(answer.primary, PathBuf::from("/w/a.cs"));
    assert_eq!(answer.reports.len(), 2);
    assert_eq!(answer.reports[0].path, PathBuf::from("/w/a.cs"));
    assert_eq!(answer.reports[0].version, Some(1));
    assert_eq!(answer.reports[0].diagnostics.len(), 1);
    assert_eq!(answer.reports[1].path, PathBuf::from("/w/b.cs"));
    assert_eq!(answer.reports[1].version, Some(1));
    assert_eq!(answer.reports[1].diagnostics.len(), 1);
    assert!(session.complete(id, Ok(report)));

    // The next pull replays the stored resultId.
    let (pull, _reply) = diagnostic_pull_spec("/w/a.cs", "class A {}", 1);
    let out = session.submit(pull, Instant::now());
    let wire = out
        .iter()
        .find_map(|message| match message {
            Message::Request { params, .. } => Some(params),
            _ => None,
        })
        .unwrap();
    assert_eq!(wire["previousResultId"], json!("r1"));

    // An unchanged report publishes nothing but retains its id.
    let id = last_request_id(&out);
    let unchanged = json!({"kind": "unchanged", "resultId": "r1"});
    let answer = session
        .take_diagnostic_pull(id, &unchanged)
        .expect("live pull");
    assert_eq!(answer.primary, PathBuf::from("/w/a.cs"));
    assert!(answer.reports.is_empty());
    assert!(session.complete(id, Ok(unchanged)));
    let (pull, _reply) = diagnostic_pull_spec("/w/a.cs", "class A {}", 1);
    let out = session.submit(pull, Instant::now());
    let wire = out
        .iter()
        .find_map(|message| match message {
            Message::Request { params, .. } => Some(params),
            _ => None,
        })
        .unwrap();
    assert_eq!(wire["previousResultId"], json!("r1"));

    // The editor retires old markers immediately on sync. A new revision needs a full report.
    session.sync(Path::new("/w/a.cs"), "class A { }", 2);
    let (pull, _reply) = diagnostic_pull_spec("/w/a.cs", "class A { }", 2);
    let out = session.submit(pull, Instant::now());
    assert!(out.iter().any(|message| matches!(message,
        Message::Request { params, .. } if params.get("previousResultId").is_none()
    )));
}

#[test]
fn pull_diagnostics_reject_stale_and_closed_documents() {
    let mut session = LanguageSession::new();
    session.set_capabilities(capabilities_json()).unwrap();
    session.sync(Path::new("/w/a.cs"), "class A {}", 1);
    let (pull, _reply) = diagnostic_pull_spec("/w/a.cs", "class A {}", 1);
    let id = last_request_id(&session.submit(pull, Instant::now()));
    session.sync(Path::new("/w/a.cs"), "class A { int x; }", 2);
    let report = json!({"kind": "full", "resultId": "r1", "items": []});
    assert!(
        session.take_diagnostic_pull(id, &report).is_none(),
        "a stale pull must not publish"
    );
    assert!(session.complete(id, Ok(report.clone())));

    // A closed document's pull answers nothing.
    let (pull, reply) = diagnostic_pull_spec("/w/a.cs", "class A { int x; }", 2);
    let id = last_request_id(&session.submit(pull, Instant::now()));
    session.close(Path::new("/w/a.cs"));
    assert!(session.take_diagnostic_pull(id, &report).is_none());
    assert!(!session.complete(id, Ok(report)));
    assert!(reply.recv().unwrap().is_err(), "close cancels the pull");
}

#[test]
fn pending_diagnostics_pull_identifies_retry_targets() {
    let mut session = LanguageSession::new();
    session.set_capabilities(capabilities_json()).unwrap();
    session.sync(Path::new("/w/a.cs"), "class A {}", 1);
    let (pull, _reply) = diagnostic_pull_spec("/w/a.cs", "class A {}", 1);
    let pull_id = last_request_id(&session.submit(pull, Instant::now()));
    let (hover, _reply) = request_spec(
        "/w/a.cs",
        "class A {}",
        1,
        LSP_METHOD_HOVER,
        Duration::from_secs(1),
    );
    let hover_id = last_request_id(&session.submit(hover, Instant::now()));
    assert_eq!(
        session.pending_diagnostics_pull(pull_id),
        Some(PathBuf::from("/w/a.cs"))
    );
    assert!(session.pending_diagnostics_pull(hover_id).is_none());
    assert!(session.diagnostics_pull_in_flight(Path::new("/w/a.cs")));
    assert!(!session.diagnostics_pull_in_flight(Path::new("/w/other.cs")));
    assert!(session.has_interactive_pending());

    let (cancels, paths) = session.cancel_pending_pulls();
    assert_eq!(cancels, vec![cancel_request_message(pull_id)]);
    assert_eq!(paths, vec![PathBuf::from("/w/a.cs")]);
    assert!(!session.diagnostics_pull_in_flight(Path::new("/w/a.cs")));
    assert!(session.pending_method(hover_id).is_some());
}

#[test]
fn restart_and_workspace_change_forget_pull_result_ids() {
    let mut session = LanguageSession::new();
    session.set_capabilities(capabilities_json()).unwrap();
    session.sync(Path::new("/w/a.cs"), "class A {}", 1);
    let (pull, _reply) = diagnostic_pull_spec("/w/a.cs", "class A {}", 1);
    let id = last_request_id(&session.submit(pull, Instant::now()));
    let report = json!({"kind": "full", "resultId": "r1", "items": []});
    assert!(session.take_diagnostic_pull(id, &report).is_some());
    assert!(session.complete(id, Ok(report)));

    session.begin_restart();
    let (pull, _reply) = diagnostic_pull_spec("/w/a.cs", "class A {}", 1);
    let out = session.submit(pull, Instant::now());
    let wire = out
        .iter()
        .find_map(|message| match message {
            Message::Request { params, .. } => Some(params),
            _ => None,
        })
        .unwrap();
    assert!(
        wire.get("previousResultId").is_none(),
        "result ids from the old process must not replay"
    );

    // A completed pull stores an id again, and workspace change clears it.
    let id = last_request_id(&out);
    let report = json!({"kind": "full", "resultId": "r2", "items": []});
    assert!(session.take_diagnostic_pull(id, &report).is_some());
    assert!(session.complete(id, Ok(report)));
    session.workspace_changed();
    session.sync(Path::new("/w/a.cs"), "class A {}", 1);
    let (pull, _reply) = diagnostic_pull_spec("/w/a.cs", "class A {}", 1);
    let out = session.submit(pull, Instant::now());
    let wire = out
        .iter()
        .find_map(|message| match message {
            Message::Request { params, .. } => Some(params),
            _ => None,
        })
        .unwrap();
    assert!(wire.get("previousResultId").is_none());
}

#[test]
fn non_csharp_documents_and_requests_are_ignored() {
    let mut session = LanguageSession::new();
    session.set_capabilities(capabilities_json()).unwrap();
    for path in [
        Path::new("/w/WorkbenchDemo.csproj"),
        Path::new("/w/settings.xml"),
        Path::new("/w/Directory.Build.props"),
        Path::new("/w/WorkbenchDemo.slnx"),
    ] {
        assert!(session.sync(path, "<Project />", 1).is_empty());
        assert!(session.close(path).is_empty());
    }
    let (reply, response) = mpsc::channel();
    let out = session.submit(
        RequestSpec {
            path: PathBuf::from("/w/Program.xaml"),
            text: "<x />".into(),
            version: 1,
            method: LSP_METHOD_HOVER.into(),
            params: json!({}),
            timeout: Duration::from_secs(1),
            cancel_key: None,
            supersede: true,
            reply,
        },
        Instant::now(),
    );
    assert!(out.is_empty());
    assert!(response.recv().unwrap().unwrap_err().contains("non-C#"));

    let frames = session.sync(Path::new("/w/Program.cs"), "class Program {}", 1);
    assert_eq!(frames.len(), 1);
    assert_eq!(session.documents().len(), 1);
}

#[test]
fn unicode_positions_use_utf16_surrogate_columns() {
    let text = "class A { string s = \"😀\"; }\n";
    let offset = text.find('😀').unwrap() + '😀'.len_utf8();
    let utf16 = position(text, offset);
    assert_eq!(utf16, Position::new(0, 24));

    let mut session = LanguageSession::new();
    session.set_capabilities(capabilities_json()).unwrap();
    let (mut request, _reply) =
        request_spec("/w/a.cs", text, 1, LSP_METHOD_HOVER, Duration::from_secs(1));
    request.params["position"] = json!(utf16);
    let out = session.submit(request, Instant::now());
    let wire = out.iter().find_map(|message| match message {
        Message::Request { params, .. } => Some(params),
        _ => None,
    });
    assert_eq!(
        wire.unwrap()["position"],
        json!({ "line": 0, "character": 24 })
    );
}

#[test]
fn incremental_change_range_is_utf16_after_astral_characters() {
    let mut session = LanguageSession::new();
    session
        .set_capabilities(json!({
            "capabilities": { "positionEncoding": "utf-16", "textDocumentSync": 2 }
        }))
        .unwrap();
    session.sync(Path::new("/w/a.cs"), "var s = \"😀\";", 1);
    let messages = session.sync(Path::new("/w/a.cs"), "var s = \"😀!\";", 2);
    let message = &messages[0];
    match message {
        Message::Notification { params, .. } => {
            let change = &params["contentChanges"][0];
            assert_eq!(
                change["range"]["start"],
                json!({ "line": 0, "character": 11 })
            );
            assert_eq!(
                change["range"]["end"],
                json!({ "line": 0, "character": 11 })
            );
            assert_eq!(change["text"], "!");
            assert_eq!(
                change["range"]["start"],
                json!(Position::new(0, 11)),
                "range serializes as LSP position"
            );
        }
        other => panic!("expected didChange, got {other:?}"),
    }
}

#[test]
fn csharp_script_uses_the_same_session_as_source() {
    let mut session = LanguageSession::new();
    let messages = session.sync(Path::new("/w/app.CSX"), "1 + 1", 1);
    assert_eq!(notify_method(&messages[0]), LSP_METHOD_DID_OPEN);
}

#[test]
fn activity_tracks_overlapping_work_and_diagnostics_until_restart() {
    let mut session = LanguageSession::new();
    session.set_capabilities(capabilities_json()).unwrap();
    let (pull, _reply) = diagnostic_pull_spec("/w/a.cs", "class A {}", 1);
    session.submit(pull, Instant::now());
    assert_eq!(session.activity(), "Analyzing");
    session.notification(
        "$/progress",
        &json!({"token":1,"value":{"kind":"begin","title":"Restoring packages"}}),
    );
    session.notification(
        "$/progress",
        &json!({"token":"rename","value":{"kind":"begin","title":"Refactoring"}}),
    );
    assert_eq!(session.activity(), "Refactoring");
    session.notification(
        "$/progress",
        &json!({"token":"rename","value":{"kind":"end"}}),
    );
    assert_eq!(session.activity(), "Restoring");
    session.notification("$/progress", &json!({"token":1,"value":{"kind":"end"}}));
    assert_eq!(session.activity(), "Analyzing");
    session.cancel_pending_pulls();
    assert_eq!(session.activity(), "");
    session.notification(
        "$/progress",
        &json!({"token":2,"value":{"kind":"begin","title":"Building project"}}),
    );
    assert_eq!(session.activity(), "Building");
    session.begin_restart();
    assert_eq!(session.activity(), "");
}

#[test]
fn rename_shows_refactoring_without_server_progress() {
    use mink_lsp::csharp::capabilities::{LSP_METHOD_PREPARE_RENAME, LSP_METHOD_RENAME};

    let mut session = LanguageSession::new();
    session.set_capabilities(capabilities_json()).unwrap();
    for method in [LSP_METHOD_PREPARE_RENAME, LSP_METHOD_RENAME] {
        let (request, _reply) =
            request_spec("/w/a.cs", "class A {}", 1, method, Duration::from_secs(5));
        let id = last_request_id(&session.submit(request, Instant::now()));
        assert_eq!(session.activity(), "Refactoring");
        session.cancel(id);
        assert_eq!(session.activity(), "");
    }
}
