use mink_lsp::roslyn::capabilities::{
    LSP_METHOD_DIAGNOSTIC, LSP_METHOD_DID_OPEN, LSP_METHOD_HOVER, MAX_RESTARTS_PER_MINUTE,
    MAX_RESTARTS_WINDOW,
};
use mink_lsp::roslyn::diagnostics::DiagnosticsReconciler;
use mink_lsp::roslyn::process::{
    CommandControl, CommandMessage, DIAGNOSTIC_PULL_DEBOUNCE, DIAGNOSTIC_PULL_QUIET,
    DIAGNOSTIC_PULL_RETRY_DELAY, DIAGNOSTIC_PULL_TIMEOUT, PROVIDER, PullSchedule, RestartBudget,
    RoslynOptions, Worker,
};
use mink_lsp::roslyn::protocol::{Message, read_message};
use mink_lsp::roslyn::requests::file_uri;
use mink_lsp::roslyn::session::{LanguageSession, RequestSpec};
use serde_json::{Value, json};
use std::path::{Path, PathBuf};
use std::sync::{Arc, Mutex, RwLock, mpsc};
use std::time::{Duration, Instant};

#[test]
fn restart_budget_allows_three_per_minute_and_manual_reset() {
    let now = Instant::now();
    let mut budget = RestartBudget::new();
    assert!(budget.can_restart(now));
    assert_eq!(budget.remaining(now), MAX_RESTARTS_PER_MINUTE);

    for attempt in 0..MAX_RESTARTS_PER_MINUTE {
        assert!(budget.can_restart(now), "attempt {attempt} is allowed");
        budget.note_restart(now);
    }
    assert!(!budget.can_restart(now));
    assert_eq!(budget.remaining(now), 0);

    // Retrying after the rolling window is allowed again.
    let later = now + MAX_RESTARTS_WINDOW + Duration::from_secs(1);
    assert!(budget.can_restart(later));
    assert_eq!(budget.remaining(later), MAX_RESTARTS_PER_MINUTE);

    // Manual retry resets an exhausted budget immediately.
    budget.reset();
    assert!(budget.can_restart(now));
}

#[test]
fn options_build_workspace_open_notifications() {
    let root = Path::new("/w/project");
    let solution = RoslynOptions::new(root).with_solution("/w/project/Demo.sln");
    assert!(!solution.auto_load());
    match solution.workspace_open_notification().unwrap() {
        Message::Notification { method, params } => {
            assert_eq!(method, "solution/open");
            assert_eq!(
                params["solution"],
                file_uri(Path::new("/w/project/Demo.sln"))
            );
        }
        other => panic!("expected notification, got {other:?}"),
    }

    let projects =
        RoslynOptions::new(root).with_projects(["/w/project/A.csproj", "/w/project/B.csproj"]);
    match projects.workspace_open_notification().unwrap() {
        Message::Notification { method, params } => {
            assert_eq!(method, "project/open");
            assert_eq!(
                params["projects"],
                json!([
                    file_uri(Path::new("/w/project/A.csproj")),
                    file_uri(Path::new("/w/project/B.csproj"))
                ])
            );
        }
        other => panic!("expected notification, got {other:?}"),
    }

    let auto = RoslynOptions::new(root);
    assert!(auto.auto_load());
    assert!(auto.workspace_open_notification().is_none());
}

#[test]
fn pull_schedule_debounces_yields_and_retries() {
    let now = Instant::now();
    let mut schedule = PullSchedule::new();
    assert!(!schedule.may_pull(now));
    schedule.set_enabled(true);
    assert!(schedule.may_pull(now));

    let path = PathBuf::from("/w/a.cs");
    schedule.schedule(path.clone(), now);
    assert!(schedule.due_now(now).is_empty(), "debounced");
    assert_eq!(
        schedule.due_now(now + DIAGNOSTIC_PULL_DEBOUNCE),
        vec![path.clone()]
    );

    // Interactive work blocks pulls for the quiet window; the scheduler's
    // deadline must be the quiet boundary, never a zero-delay spin.
    schedule.schedule(path.clone(), now);
    schedule.note_interactive(now);
    assert!(!schedule.may_pull(now));
    assert_eq!(
        schedule.next_deadline(now),
        Some(now + DIAGNOSTIC_PULL_QUIET)
    );
    assert!(schedule.may_pull(now + DIAGNOSTIC_PULL_QUIET));

    // Requeue after cancellation waits for another debounce.
    schedule.requeue(path.clone(), now);
    assert!(schedule.due_now(now).is_empty());
    assert_eq!(
        schedule.due_now(now + DIAGNOSTIC_PULL_DEBOUNCE),
        vec![path.clone()]
    );

    // An in-flight pull past the timeout is rescheduled once.
    schedule.mark_submitted(&path, now);
    schedule.watchdog(now + DIAGNOSTIC_PULL_TIMEOUT);
    assert!(
        schedule
            .due_now(now + DIAGNOSTIC_PULL_TIMEOUT + DIAGNOSTIC_PULL_RETRY_DELAY)
            .contains(&path)
    );
}

fn test_session() -> LanguageSession {
    let mut session = LanguageSession::new();
    session
        .set_capabilities(json!({
            "capabilities": {
                "positionEncoding": "utf-16",
                "textDocumentSync": 2,
                "diagnosticProvider": {}
            }
        }))
        .unwrap();
    session
}

#[test]
fn server_requests_are_answered_and_update_negotiated_capabilities() {
    let options = RoslynOptions::new("/w");
    let (inbound, commands) = mpsc::sync_channel(8);
    let capabilities = Arc::new(RwLock::new(None));
    let mut session = LanguageSession::new();
    session
        .set_capabilities(json!({ "capabilities": { "positionEncoding": "utf-16" } }))
        .unwrap();
    let mut reconciler = DiagnosticsReconciler::new("csharp-test-process-caps", PROVIDER);
    let mut pulls = PullSchedule::new();
    let mut writer = Vec::new();
    {
        let mut worker = Worker {
            options: &options,
            commands: &commands,
            inbound: &inbound,
            capabilities: &capabilities,
            session: &mut session,
            reconciler: &mut reconciler,
        };
        worker
            .handle_server_message(
                &mut writer,
                Message::Request {
                    id: 7,
                    method: "workspace/configuration".into(),
                    params: json!({ "items": [{ "section": "a" }, { "section": "b" }] }),
                },
                &mut pulls,
            )
            .unwrap();
        worker
            .handle_server_message(
                &mut writer,
                Message::Request {
                    id: 8,
                    method: "client/registerCapability".into(),
                    params: json!({
                        "registrations": [
                            { "method": "textDocument/diagnostic", "registerOptions": {} },
                            { "method": "textDocument/didChange", "registerOptions": { "syncKind": 2 } }
                        ]
                    }),
                },
                &mut pulls,
            )
            .unwrap();
        assert!(pulls.enabled());
    }
    assert!(session.capabilities().unwrap().pull_diagnostics);
    assert!(session.capabilities().unwrap().incremental_sync);
    assert!(capabilities.read().unwrap().is_some());
    let mut reader = std::io::Cursor::new(writer);
    assert_eq!(
        read_message(&mut reader).unwrap(),
        Message::Response {
            id: 7,
            result: json!([null, null]),
        }
    );
    assert_eq!(
        read_message(&mut reader).unwrap(),
        Message::Response {
            id: 8,
            result: Value::Null,
        }
    );
}

#[test]
fn pull_response_reaches_reconciler_and_dispatches_diagnostics_event() {
    use mink_runtime::events::{Event, subscribe, unsubscribe};
    let language = "csharp-test-process-pull";
    let events = Arc::new(Mutex::new(Vec::new()));
    let sink = Arc::clone(&events);
    let subscription = subscribe(move |event| {
        sink.lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
            .push(event.clone());
    });

    let options = RoslynOptions::new("/w");
    let (inbound, commands) = mpsc::sync_channel(8);
    let capabilities = Arc::new(RwLock::new(None));
    let mut session = test_session();
    session.sync(Path::new("/w/a.cs"), "class A {}", 1);
    let (reply, response) = mpsc::channel();
    let out = session.submit(
        RequestSpec {
            path: PathBuf::from("/w/a.cs"),
            text: "class A {}".into(),
            version: 1,
            method: LSP_METHOD_DIAGNOSTIC.into(),
            params: json!({}),
            timeout: Duration::from_secs(5),
            cancel_key: Some("diagnostics:/w/a.cs".into()),
            supersede: true,
            reply,
        },
        Instant::now(),
    );
    let pull_id = out
        .iter()
        .find_map(|message| match message {
            Message::Request { id, .. } => Some(*id),
            _ => None,
        })
        .unwrap();
    let mut reconciler = DiagnosticsReconciler::new(language, PROVIDER);
    let mut pulls = PullSchedule::new();
    pulls.set_enabled(true);
    pulls.mark_submitted(Path::new("/w/a.cs"), Instant::now());
    let mut writer = Vec::new();
    {
        let mut worker = Worker {
            options: &options,
            commands: &commands,
            inbound: &inbound,
            capabilities: &capabilities,
            session: &mut session,
            reconciler: &mut reconciler,
        };
        worker
            .handle_server_message(
                &mut writer,
                Message::Response {
                    id: pull_id,
                    result: json!({
                        "kind": "full",
                        "resultId": "r1",
                        "items": [{
                            "range": {
                                "start": { "line": 0, "character": 0 },
                                "end": { "line": 0, "character": 5 }
                            },
                            "severity": 1,
                            "message": "boom"
                        }]
                    }),
                },
                &mut pulls,
            )
            .unwrap();
    }
    assert!(writer.is_empty(), "responses do not write frames");
    assert!(response.recv().unwrap().is_ok());
    assert!(!pulls.in_flight.contains_key(Path::new("/w/a.cs")));
    let events = events.lock().unwrap();
    let updated: Vec<&mink_runtime::events::LspDiagnosticsUpdated> = events
        .iter()
        .filter_map(|event| match event {
            Event::LspDiagnosticsUpdated(payload) if payload.language == language => {
                Some(payload)
            }
            _ => None,
        })
        .collect();
    assert_eq!(updated.len(), 1);
    assert_eq!(updated[0].uri, file_uri(Path::new("/w/a.cs")));
    assert_eq!(updated[0].error_count, 1);
    assert_eq!(updated[0].warning_count, 0);
    unsubscribe(subscription);
}

#[test]
fn hover_request_is_forwarded_and_answered() {
    // Guards the generic request path: no subprocess, in-memory writer.
    let options = RoslynOptions::new("/w");
    let (inbound, commands) = mpsc::sync_channel(8);
    let capabilities = Arc::new(RwLock::new(None));
    let mut session = test_session();
    let mut reconciler = DiagnosticsReconciler::new("csharp-test-process-hover", PROVIDER);
    let mut pulls = PullSchedule::new();
    let (reply, response) = mpsc::channel();
    let mut writer = Vec::new();
    {
        let mut worker = Worker {
            options: &options,
            commands: &commands,
            inbound: &inbound,
            capabilities: &capabilities,
            session: &mut session,
            reconciler: &mut reconciler,
        };
        let control = worker
            .handle_command(
                &mut writer,
                CommandMessage::Request(RequestSpec {
                    path: PathBuf::from("/w/a.cs"),
                    text: "class A {}".into(),
                    version: 1,
                    method: LSP_METHOD_HOVER.into(),
                    params: json!({ "position": { "line": 0, "character": 1 } }),
                    timeout: Duration::from_secs(5),
                    cancel_key: None,
                    supersede: true,
                    reply,
                }),
                &mut pulls,
            )
            .unwrap();
        assert!(matches!(control, CommandControl::Continue));
    }
    let mut reader = std::io::Cursor::new(writer);
    // First frame opens the document, second is the hover request.
    let open = read_message(&mut reader).unwrap();
    assert!(matches!(
        open,
        Message::Notification { method, .. } if method == LSP_METHOD_DID_OPEN
    ));
    let request = read_message(&mut reader).unwrap();
    let id = match request {
        Message::Request { id, method, .. } => {
            assert_eq!(method, LSP_METHOD_HOVER);
            id
        }
        other => panic!("expected request, got {other:?}"),
    };
    let mut sink = Vec::new();
    {
        let mut worker = Worker {
            options: &options,
            commands: &commands,
            inbound: &inbound,
            capabilities: &capabilities,
            session: &mut session,
            reconciler: &mut reconciler,
        };
        worker
            .handle_server_message(
                &mut sink,
                Message::Response {
                    id,
                    result: json!({ "contents": "class A" }),
                },
                &mut pulls,
            )
            .unwrap();
    }
    assert!(sink.is_empty(), "responses do not write frames");
    assert_eq!(response.recv().unwrap().unwrap()["contents"], "class A");
}
