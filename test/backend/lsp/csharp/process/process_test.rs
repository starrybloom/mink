use mink_lsp::csharp::capabilities::{
    LSP_METHOD_CANCEL_REQUEST, LSP_METHOD_COMPLETION, LSP_METHOD_DIAGNOSTIC, LSP_METHOD_DID_CHANGE,
    LSP_METHOD_DID_CLOSE, LSP_METHOD_DID_OPEN, LSP_METHOD_HOVER, MAX_RESTARTS_PER_MINUTE,
    MAX_RESTARTS_WINDOW,
};
use mink_lsp::csharp::diagnostics::DiagnosticsReconciler;
use mink_lsp::csharp::listener::{
    LanguageDiagnostic, LanguageEvents, LanguageListener, LoadPhase, LoadState, STATE_FAILED,
    STATE_LOAD_FAILED, STATE_LOADING, STATE_READY, STATE_RESTARTING,
};
use mink_lsp::csharp::process::{
    CommandControl, CommandMessage, DIAGNOSTIC_PULL_DEBOUNCE, DIAGNOSTIC_PULL_QUIET,
    DIAGNOSTIC_PULL_RETRY_DELAY, DIAGNOSTIC_PULL_TIMEOUT, DownOutcome, Incoming, LoopEnd, PROVIDER,
    PullSchedule, RestartBudget, RoslynOptions, Worker, wait_for_manual_retry,
    wait_for_restart_countdown,
};
use mink_lsp::csharp::protocol::{Message, read_message};
use mink_lsp::csharp::requests::file_uri;
use mink_lsp::csharp::session::{
    DID_CHANGE_DEBOUNCE, DID_CHANGE_MAX_DELAY, LanguageSession, RequestSpec,
};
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
fn project_references_expand_transitively_without_cycles_or_comments() {
    let root = temp_workspace("references").canonicalize().unwrap();
    std::fs::write(root.join("Excluded.csproj"), "<Project />").unwrap();
    std::fs::create_dir_all(root.join("Lib")).unwrap();
    std::fs::create_dir_all(root.join("Shared")).unwrap();
    std::fs::write(
        root.join("App.csproj"),
        r#"<Project Sdk="Microsoft.NET.Sdk">
  <!-- <ProjectReference Include="Excluded.csproj" /> -->
  <ItemGroup>
    <ProjectReference Include=".\Lib\Lib.csproj" />
    <ProjectReference Include="Missing/Missing.csproj" />
    <ProjectReference Include="Excluded.csproj" Condition="false" />
  </ItemGroup>
</Project>
"#,
    )
    .unwrap();
    std::fs::write(
        root.join("Lib/Lib.csproj"),
        r#"<Project Sdk="Microsoft.NET.Sdk">
  <ItemGroup>
    <ProjectReference Include="$(MSBuildThisFileDirectory)..\Shared\Shared.csproj" />
    <ProjectReference Include="../App.csproj" />
  </ItemGroup>
</Project>
"#,
    )
    .unwrap();
    std::fs::write(
        root.join("Shared/Shared.csproj"),
        r#"<Project Sdk="Microsoft.NET.Sdk"><ItemGroup><ProjectReference Include="../Lib/Lib.csproj" /></ItemGroup></Project>"#,
    )
    .unwrap();

    let notification = RoslynOptions::new(&root)
        .select_project("App.csproj")
        .workspace_open_notification()
        .unwrap();
    match notification {
        Message::Notification { method, params } => {
            assert_eq!(method, "project/open");
            assert_eq!(
                params["projects"],
                json!([
                    file_uri(&root.join("App.csproj")),
                    file_uri(&root.join("Lib/Lib.csproj")),
                    file_uri(&root.join("Shared/Shared.csproj")),
                ])
            );
        }
        other => panic!("expected project/open, got {other:?}"),
    }
    std::fs::remove_dir_all(root).unwrap();
}

#[test]
fn load_state_times_out_once_and_ignores_late_transitions() {
    let recorder = RecordingListener::new();
    let events = LanguageEvents::new(Some(recorder.clone()));
    let mut load = LoadState::new(0);
    load.begin_loading(&events, "/w/App.csproj");
    load.arm_timeout(Duration::from_millis(50));
    let deadline = load.deadline().expect("loading deadline armed");
    assert!(!load.expire(
        &events,
        "Timed out loading /w/App.csproj after 50 ms",
        deadline - Duration::from_millis(1),
    ));
    assert!(load.expire(
        &events,
        "Timed out loading /w/App.csproj after 50 ms",
        deadline,
    ));
    assert_eq!(load.phase(), LoadPhase::LoadFailed);
    assert!(load.deadline().is_none());
    assert!(!load.expire(&events, "duplicate", deadline));
    assert!(
        !load.mark_ready(&events, "/w/App.csproj"),
        "late readiness after timeout must be ignored"
    );
    let statuses = recorder.statuses();
    assert_eq!(statuses.len(), 2, "{statuses:?}");
    assert_eq!(statuses[0].0, STATE_LOADING);
    assert_eq!(
        statuses[1],
        (
            STATE_LOAD_FAILED.into(),
            "Timed out loading /w/App.csproj after 50 ms".into(),
            0,
            0,
        )
    );
}

#[test]
fn ready_or_explicit_failure_clears_the_loading_timeout() {
    let recorder = RecordingListener::new();
    let events = LanguageEvents::new(Some(recorder.clone()));

    let mut ready = LoadState::new(0);
    ready.begin_loading(&events, "/w/App.csproj");
    ready.arm_timeout(Duration::from_millis(50));
    assert!(ready.mark_ready(&events, "/w/App.csproj"));
    assert!(ready.deadline().is_none());
    assert!(!ready.expire(
        &events,
        "late timeout",
        Instant::now() + Duration::from_secs(1)
    ));
    assert!(
        !ready.mark_load_failed(&events, "late error"),
        "a completed analysis stays ready"
    );

    let mut failed = LoadState::new(0);
    failed.begin_loading(&events, "/w/App.csproj");
    failed.arm_timeout(Duration::from_millis(50));
    assert!(failed.mark_load_failed(&events, "SDK missing"));
    assert!(failed.deadline().is_none());
    assert!(!failed.expire(
        &events,
        "late timeout",
        Instant::now() + Duration::from_secs(1)
    ));
    assert!(
        !failed.mark_ready(&events, "/w/App.csproj"),
        "late readiness after load failure must be ignored"
    );
    let statuses = recorder.statuses();
    assert_eq!(statuses.len(), 4, "{statuses:?}");
    assert_eq!(statuses[1].0, STATE_READY);
    assert_eq!(statuses[3].0, STATE_LOAD_FAILED);
}

#[cfg(unix)]
#[test]
fn worker_load_timeout_surfaces_failure_preserves_edits_and_allows_manual_retry() {
    let recorder = RecordingListener::new();
    let events = Arc::new(LanguageEvents::new(Some(recorder.clone())));
    let options = RoslynOptions::new("/w")
        .with_projects(["/w/App.csproj"])
        .with_load_timeout(Duration::from_millis(80));
    let (inbound, commands) = mpsc::sync_channel::<Incoming>(8);
    let capabilities = Arc::new(RwLock::new(None));
    let mut session = test_session();
    let mut reconciler = DiagnosticsReconciler::new("csharp-test-load-timeout", PROVIDER)
        .with_events(Arc::clone(&events));
    let mut pulls = PullSchedule::new();
    let mut writer = Vec::new();
    let mut load = LoadState::new(0);
    load.begin_loading(events.as_ref(), &options.load_detail());
    load.arm_timeout(options.load_timeout);

    // Typing continues while the project is still loading.
    inbound
        .send(Incoming::Command(CommandMessage::Sync {
            path: PathBuf::from("/w/App.cs"),
            text: "class App { int edited; }".into(),
            version: 2,
        }))
        .unwrap();

    let mut child = std::process::Command::new("sh")
        .args(["-c", "sleep 5"])
        .spawn()
        .unwrap();
    let started = Instant::now();
    let outcome = {
        let mut worker = Worker {
            options: &options,
            commands: &commands,
            inbound: &inbound,
            capabilities: &capabilities,
            session: &mut session,
            reconciler: &mut reconciler,
            events: &events,
            load: &mut load,
        };
        worker.service_loop(&mut child, &mut writer, &mut pulls)
    };
    let elapsed = started.elapsed();
    let _ = child.kill();
    let _ = child.wait();
    match outcome {
        LoopEnd::LoadFailed(detail) => assert!(
            detail.contains("Timed out loading /w/App.csproj"),
            "{detail}"
        ),
        _ => panic!("expected load timeout failure"),
    }
    assert!(
        elapsed >= Duration::from_millis(60) && elapsed < Duration::from_secs(4),
        "worker should idle until the load deadline: {elapsed:?}"
    );
    let statuses = recorder.statuses();
    assert_eq!(statuses.len(), 2, "{statuses:?}");
    assert_eq!(statuses[0].0, STATE_LOADING);
    assert_eq!(statuses[1].0, STATE_LOAD_FAILED);
    assert!(statuses[1].1.contains("Timed out loading"), "{statuses:?}");
    assert_eq!((statuses[1].2, statuses[1].3), (0, 0));

    // A late readiness notification after the timeout cannot regress state.
    {
        let mut worker = Worker {
            options: &options,
            commands: &commands,
            inbound: &inbound,
            capabilities: &capabilities,
            session: &mut session,
            reconciler: &mut reconciler,
            events: &events,
            load: &mut load,
        };
        worker
            .handle_server_message(
                &mut writer,
                Message::Notification {
                    method: "workspace/projectInitializationComplete".into(),
                    params: json!({}),
                },
                &mut pulls,
            )
            .unwrap();
    }
    assert_eq!(recorder.statuses().len(), 2);

    // The edit made while loading is retained in memory for replay.
    let document = session.documents().get(Path::new("/w/App.cs")).unwrap();
    assert_eq!(document.version, 2);
    assert_eq!(document.text, "class App { int edited; }");

    // Another edit made while failed is kept, and manual retry replays latest.
    inbound
        .send(Incoming::Command(CommandMessage::Sync {
            path: PathBuf::from("/w/App.cs"),
            text: "class App { int retried; }".into(),
            version: 3,
        }))
        .unwrap();
    inbound
        .send(Incoming::Command(CommandMessage::Restart))
        .unwrap();
    let mut budget = RestartBudget::new();
    let outcome = wait_for_manual_retry(
        &commands,
        &mut session,
        &mut reconciler,
        &mut budget,
        "Timed out loading /w/App.csproj",
    );
    assert_eq!(outcome, DownOutcome::ManualRetry);
    let replay = session.replay_open_documents();
    assert_eq!(replay.len(), 1, "{replay:?}");
    match &replay[0] {
        Message::Notification { method, params } => {
            assert_eq!(method, LSP_METHOD_DID_OPEN);
            assert_eq!(params["textDocument"]["version"], 3);
            assert_eq!(params["textDocument"]["text"], "class App { int retried; }");
        }
        other => panic!("expected didOpen replay, got {other:?}"),
    }
}

#[test]
fn diagnostics_yield_between_documents_without_spinning_or_losing_work() {
    let now = Instant::now();
    let mut pulls = PullSchedule::new();
    pulls.set_enabled(true);
    let paths = [PathBuf::from("A.cs"), PathBuf::from("B.cs")];
    pulls.schedule_all(paths.iter().cloned(), now);
    assert_eq!(pulls.due_now(now), vec![paths[0].clone()]);
    pulls.mark_submitted(&paths[0], now);
    assert!(pulls.due_now(now).is_empty());
    assert_eq!(
        pulls.next_deadline(now),
        Some(now + DIAGNOSTIC_PULL_TIMEOUT)
    );
    pulls.finished(&paths[0]);
    assert_eq!(pulls.due_now(now), vec![paths[1].clone()]);
    assert!(pulls.due_now(now).is_empty());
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
        let events = Arc::new(LanguageEvents::none());
        let mut load = LoadState::new(0);
        let mut worker = Worker {
            options: &options,
            commands: &commands,
            inbound: &inbound,
            capabilities: &capabilities,
            session: &mut session,
            reconciler: &mut reconciler,
            events: &events,
            load: &mut load,
        };
        worker
            .handle_server_message(
                &mut writer,
                Message::Request {
                    id: 7,
                    method: "workspace/configuration".into(),
                    params: json!({ "items": [
                        { "section": "a" },
                        { "section": "csharp|background_analysis.dotnet_analyzer_diagnostics_scope" },
                        { "section": "csharp|background_analysis.dotnet_compiler_diagnostics_scope" },
                        { "section": "visual_basic|background_analysis.dotnet_analyzer_diagnostics_scope" },
                        { "section": "csharp|code_lens.dotnet_enable_references_code_lens" },
                        { "section": "csharp|code_lens.dotnet_enable_tests_code_lens" },
                        { "section": "visual_basic|code_lens.dotnet_enable_references_code_lens" },
                        { "section": "csharp|completion.dotnet_show_completion_items_from_unimported_namespaces" }
                    ] }),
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
            // Explicit answers keep Roslyn scoped to open files even if its
            // defaults change; unknown sections keep Roslyn's own default.
            result: json!([
                null,
                "openFiles",
                "openFiles",
                "openFiles",
                "true",
                "false",
                "false",
                "true"
            ]),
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
        let events = Arc::new(LanguageEvents::none());
        let mut load = LoadState::new(0);
        let mut worker = Worker {
            options: &options,
            commands: &commands,
            inbound: &inbound,
            capabilities: &capabilities,
            session: &mut session,
            reconciler: &mut reconciler,
            events: &events,
            load: &mut load,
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
            Event::LspDiagnosticsUpdated(payload) if payload.language == language => Some(payload),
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
        let events = Arc::new(LanguageEvents::none());
        let mut load = LoadState::new(0);
        let mut worker = Worker {
            options: &options,
            commands: &commands,
            inbound: &inbound,
            capabilities: &capabilities,
            session: &mut session,
            reconciler: &mut reconciler,
            events: &events,
            load: &mut load,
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
        let events = Arc::new(LanguageEvents::none());
        let mut load = LoadState::new(0);
        let mut worker = Worker {
            options: &options,
            commands: &commands,
            inbound: &inbound,
            capabilities: &capabilities,
            session: &mut session,
            reconciler: &mut reconciler,
            events: &events,
            load: &mut load,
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

struct RecordingListener {
    statuses: Mutex<Vec<(String, String, u32, u32)>>,
    diagnostics: Mutex<Vec<(String, i64, Vec<LanguageDiagnostic>)>>,
}

impl RecordingListener {
    fn new() -> Arc<Self> {
        Arc::new(Self {
            statuses: Mutex::new(Vec::new()),
            diagnostics: Mutex::new(Vec::new()),
        })
    }

    fn statuses(&self) -> Vec<(String, String, u32, u32)> {
        self.statuses.lock().unwrap().clone()
    }

    fn diagnostics(&self) -> Vec<(String, i64, Vec<LanguageDiagnostic>)> {
        self.diagnostics.lock().unwrap().clone()
    }
}

impl LanguageListener for RecordingListener {
    fn status(&self, state: String, detail: String, attempt: u32, delay_seconds: u32) {
        self.statuses
            .lock()
            .unwrap()
            .push((state, detail, attempt, delay_seconds));
    }

    fn diagnostics(&self, path: String, version: i64, items: Vec<LanguageDiagnostic>) {
        self.diagnostics
            .lock()
            .unwrap()
            .push((path, version, items));
    }
}

fn temp_workspace(label: &str) -> PathBuf {
    use std::sync::atomic::{AtomicU64, Ordering};
    static COUNTER: AtomicU64 = AtomicU64::new(0);
    let unique = COUNTER.fetch_add(1, Ordering::Relaxed);
    let dir =
        std::env::temp_dir().join(format!("mink-lsp-{label}-{}-{unique}", std::process::id()));
    std::fs::create_dir_all(&dir).unwrap();
    dir
}

#[test]
fn restart_plan_counts_attempts_and_delays_within_budget() {
    let now = Instant::now();
    let mut budget = RestartBudget::new();
    let first = budget.plan_restart(now).unwrap();
    assert_eq!((first.attempt, first.delay_seconds), (1, 1));
    let second = budget.plan_restart(now).unwrap();
    assert_eq!((second.attempt, second.delay_seconds), (2, 2));
    let third = budget.plan_restart(now).unwrap();
    assert_eq!((third.attempt, third.delay_seconds), (3, 4));
    assert!(budget.plan_restart(now).is_none());
    assert_eq!(budget.attempts_in_window(now), MAX_RESTARTS_PER_MINUTE);

    // A new failure after the rolling window gets a fresh attempt number.
    let later = now + MAX_RESTARTS_WINDOW + Duration::from_secs(1);
    let restart = budget.plan_restart(later).unwrap();
    assert_eq!((restart.attempt, restart.delay_seconds), (1, 1));

    // Manual retry clears the exhausted window immediately.
    budget.reset();
    let manual = budget.plan_restart(now).unwrap();
    assert_eq!((manual.attempt, manual.delay_seconds), (1, 1));
}

#[test]
fn options_select_project_or_solution_and_validate_files() {
    let root = temp_workspace("options");
    std::fs::write(root.join("Demo.csproj"), "<Project />").unwrap();
    std::fs::write(root.join("Demo.sln"), "").unwrap();
    std::fs::write(root.join("Demo.slnx"), "<Solution />").unwrap();
    std::fs::write(root.join("notes.txt"), "x").unwrap();

    let project = RoslynOptions::new(&root).select_project("Demo.csproj");
    assert!(!project.auto_load());
    assert_eq!(project.projects, vec![root.join("Demo.csproj")]);
    project.validate_selection().unwrap();
    match project.workspace_open_notification().unwrap() {
        Message::Notification { method, params } => {
            assert_eq!(method, "project/open");
            assert_eq!(
                params["projects"],
                json!([file_uri(&root.join("Demo.csproj"))])
            );
        }
        other => panic!("expected project/open, got {other:?}"),
    }

    let solution = RoslynOptions::new(&root).select_project("Demo.sln");
    solution.validate_selection().unwrap();
    match solution.workspace_open_notification().unwrap() {
        Message::Notification { method, params } => {
            assert_eq!(method, "solution/open");
            assert_eq!(params["solution"], file_uri(&root.join("Demo.sln")));
        }
        other => panic!("expected solution/open, got {other:?}"),
    }
    let slnx = RoslynOptions::new(&root).select_project(&root.join("Demo.slnx").to_string_lossy());
    slnx.validate_selection().unwrap();
    assert_eq!(slnx.solution, Some(root.join("Demo.slnx")));

    let missing = RoslynOptions::new(&root).select_project("Missing.csproj");
    assert!(
        missing
            .validate_selection()
            .unwrap_err()
            .contains("Project not found")
    );
    let unsupported = RoslynOptions::new(&root).select_project("notes.txt");
    assert!(
        unsupported
            .validate_selection()
            .unwrap_err()
            .contains("Unsupported project or solution")
    );
    let absent_root = RoslynOptions::new(root.join("absent"));
    assert!(
        absent_root
            .validate_selection()
            .unwrap_err()
            .contains("Workspace folder not found")
    );
    let auto = RoslynOptions::new(&root).select_project("   ");
    assert!(auto.auto_load());
    std::fs::remove_dir_all(root).unwrap();
}

#[test]
fn worker_emits_loading_ready_and_load_failed_statuses() {
    let recorder = RecordingListener::new();
    let events = Arc::new(LanguageEvents::new(Some(recorder.clone())));
    let options = RoslynOptions::new("/w").with_projects(["/w/Demo.csproj"]);
    let (inbound, commands) = mpsc::sync_channel(8);
    let capabilities = Arc::new(RwLock::new(None));
    let mut session = test_session();
    let mut reconciler =
        DiagnosticsReconciler::new("csharp-test-ready", PROVIDER).with_events(Arc::clone(&events));
    let mut pulls = PullSchedule::new();
    let mut writer = Vec::new();
    let mut load = LoadState::new(0);
    load.begin_loading(events.as_ref(), &options.load_detail());
    {
        let mut worker = Worker {
            options: &options,
            commands: &commands,
            inbound: &inbound,
            capabilities: &capabilities,
            session: &mut session,
            reconciler: &mut reconciler,
            events: &events,
            load: &mut load,
        };
        for _ in 0..2 {
            worker
                .handle_server_message(
                    &mut writer,
                    Message::Notification {
                        method: "workspace/projectInitializationComplete".into(),
                        params: json!({}),
                    },
                    &mut pulls,
                )
                .unwrap();
        }
    }
    let statuses = recorder.statuses();
    assert_eq!(
        statuses.len(),
        2,
        "ready must be emitted exactly once per attempt: {statuses:?}"
    );
    assert_eq!(
        statuses[0],
        (STATE_LOADING.into(), "/w/Demo.csproj".into(), 0, 0)
    );
    assert_eq!(
        statuses[1],
        (STATE_READY.into(), "/w/Demo.csproj".into(), 0, 0)
    );

    // A project load error on a later attempt emits loadFailed and suppresses
    // late readiness for that attempt.
    let mut load = LoadState::new(2);
    load.begin_loading(events.as_ref(), &options.load_detail());
    {
        let mut worker = Worker {
            options: &options,
            commands: &commands,
            inbound: &inbound,
            capabilities: &capabilities,
            session: &mut session,
            reconciler: &mut reconciler,
            events: &events,
            load: &mut load,
        };
        worker
            .handle_server_message(
                &mut writer,
                Message::Notification {
                    method: "window/logMessage".into(),
                    params: json!({ "type": 1, "message": "[project/open] [LanguageServerProjectSystem] Error while loading /w/A.csproj: The SDK 'Example' specified could not be found.  /w/A.csproj" }),
                },
                &mut pulls,
            )
            .unwrap();
        worker
            .handle_server_message(
                &mut writer,
                Message::Notification {
                    method: "workspace/projectInitializationComplete".into(),
                    params: json!({}),
                },
                &mut pulls,
            )
            .unwrap();
    }
    let statuses = recorder.statuses();
    assert_eq!(statuses.len(), 4, "{statuses:?}");
    assert_eq!(statuses[2].0, STATE_LOADING);
    assert_eq!(statuses[2].2, 2);
    assert_eq!(statuses[3].0, STATE_LOAD_FAILED);
    assert_eq!(
        statuses[3].1,
        "The SDK 'Example' specified could not be found."
    );
    assert_eq!((statuses[3].2, statuses[3].3), (2, 0));
}

#[test]
fn worker_forwards_push_and_pull_diagnostics_to_language_listener() {
    let recorder = RecordingListener::new();
    let events = Arc::new(LanguageEvents::new(Some(recorder.clone())));
    let options = RoslynOptions::new("/w");
    let (inbound, commands) = mpsc::sync_channel(8);
    let capabilities = Arc::new(RwLock::new(None));
    let mut session = test_session();
    session.sync(Path::new("/w/a.cs"), "class A {}", 3);
    let mut reconciler = DiagnosticsReconciler::new("csharp-test-worker-listener", PROVIDER)
        .with_events(Arc::clone(&events));
    reconciler.open_document(&file_uri(Path::new("/w/a.cs")), Some(3));
    let mut pulls = PullSchedule::new();
    let mut writer = Vec::new();
    let mut load = LoadState::new(0);
    {
        let mut worker = Worker {
            options: &options,
            commands: &commands,
            inbound: &inbound,
            capabilities: &capabilities,
            session: &mut session,
            reconciler: &mut reconciler,
            events: &events,
            load: &mut load,
        };
        worker
            .handle_server_message(
                &mut writer,
                Message::Notification {
                    method: "textDocument/publishDiagnostics".into(),
                    params: json!({
                        "uri": file_uri(Path::new("/w/a.cs")),
                        "version": 3,
                        "diagnostics": [{
                            "range": {
                                "start": { "line": 0, "character": 0 },
                                "end": { "line": 0, "character": 5 }
                            },
                            "severity": 1,
                            "code": "CS0103",
                            "message": "missing"
                        }]
                    }),
                },
                &mut pulls,
            )
            .unwrap();
        // Stale push for an earlier version is dropped before the listener.
        worker
            .handle_server_message(
                &mut writer,
                Message::Notification {
                    method: "textDocument/publishDiagnostics".into(),
                    params: json!({
                        "uri": file_uri(Path::new("/w/a.cs")),
                        "version": 2,
                        "diagnostics": []
                    }),
                },
                &mut pulls,
            )
            .unwrap();
    }
    let diagnostics = recorder.diagnostics();
    assert_eq!(diagnostics.len(), 1, "{diagnostics:?}");
    assert_eq!(diagnostics[0].0, "/w/a.cs");
    assert_eq!(diagnostics[0].1, 3);
    let item = &diagnostics[0].2[0];
    assert_eq!(item.code, "CS0103");
    assert_eq!(item.message, "missing");
    assert_eq!(item.severity, "error");
    assert_eq!((item.start_line, item.start_column), (0, 0));
    assert_eq!((item.end_line, item.end_column), (0, 5));

    // Pull response for the same document reaches the same listener.
    let (reply, _response) = mpsc::channel();
    let out = session.submit(
        RequestSpec {
            path: PathBuf::from("/w/a.cs"),
            text: "class A {}".into(),
            version: 3,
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
    {
        let mut worker = Worker {
            options: &options,
            commands: &commands,
            inbound: &inbound,
            capabilities: &capabilities,
            session: &mut session,
            reconciler: &mut reconciler,
            events: &events,
            load: &mut load,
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
                                "start": { "line": 1, "character": 2 },
                                "end": { "line": 1, "character": 4 }
                            },
                            "severity": 2,
                            "message": "warn"
                        }]
                    }),
                },
                &mut pulls,
            )
            .unwrap();
    }
    let diagnostics = recorder.diagnostics();
    assert_eq!(diagnostics.len(), 2, "{diagnostics:?}");
    assert_eq!(diagnostics[1].0, "/w/a.cs");
    assert_eq!(diagnostics[1].1, 3);
    assert_eq!(diagnostics[1].2.len(), 1);
    assert_eq!(diagnostics[1].2[0].severity, "warning");
    assert_eq!(diagnostics[1].2[0].code, "");
    assert_eq!(
        (
            diagnostics[1].2[0].start_line,
            diagnostics[1].2[0].start_column,
            diagnostics[1].2[0].end_line,
            diagnostics[1].2[0].end_column
        ),
        (1, 2, 1, 4)
    );
}

#[test]
fn restart_countdown_waits_records_edits_and_shutdown_cancels_it() {
    let (sender, commands) = mpsc::sync_channel::<Incoming>(16);
    let _sender = sender.clone();
    let mut session = test_session();
    let mut reconciler = DiagnosticsReconciler::new("csharp-test-countdown", PROVIDER);
    let mut budget = RestartBudget::new();
    let (reply, response) = mpsc::channel();
    sender
        .send(Incoming::Command(CommandMessage::Sync {
            path: PathBuf::from("/w/a.cs"),
            text: "class A { int x; }".into(),
            version: 4,
        }))
        .unwrap();
    sender
        .send(Incoming::Command(CommandMessage::Request(RequestSpec {
            path: PathBuf::from("/w/a.cs"),
            text: "class A { int x; }".into(),
            version: 4,
            method: LSP_METHOD_HOVER.into(),
            params: json!({}),
            timeout: Duration::from_secs(5),
            cancel_key: None,
            supersede: true,
            reply,
        })))
        .unwrap();

    let start = Instant::now();
    let outcome = wait_for_restart_countdown(
        &commands,
        &mut session,
        &mut reconciler,
        &mut budget,
        Duration::from_millis(80),
        "Roslyn exited",
    );
    assert_eq!(outcome, DownOutcome::Retry);
    assert!(
        start.elapsed() >= Duration::from_millis(60),
        "countdown must actually wait: {:?}",
        start.elapsed()
    );
    let error = response.recv().unwrap().unwrap_err();
    assert!(error.contains("restarting"), "{error}");
    let replay = session.replay_open_documents();
    assert_eq!(replay.len(), 1, "{replay:?}");
    match &replay[0] {
        Message::Notification { method, params } => {
            assert_eq!(method, LSP_METHOD_DID_OPEN);
            assert_eq!(params["textDocument"]["version"], 4);
            assert_eq!(params["textDocument"]["text"], "class A { int x; }");
        }
        other => panic!("expected didOpen replay, got {other:?}"),
    }

    // Closing the workspace during a long countdown cancels the pending
    // restart immediately instead of sleeping through the delay.
    sender
        .send(Incoming::Command(CommandMessage::Shutdown))
        .unwrap();
    let start = Instant::now();
    let outcome = wait_for_restart_countdown(
        &commands,
        &mut session,
        &mut reconciler,
        &mut budget,
        Duration::from_secs(30),
        "Roslyn exited",
    );
    assert_eq!(outcome, DownOutcome::Shutdown);
    assert!(start.elapsed() < Duration::from_secs(2));
}

#[test]
fn manual_retry_resets_budget_and_shutdown_ends_the_failed_wait() {
    let (sender, commands) = mpsc::sync_channel::<Incoming>(8);
    let _sender = sender.clone();
    let mut session = test_session();
    let mut reconciler = DiagnosticsReconciler::new("csharp-test-manual", PROVIDER);
    let mut budget = RestartBudget::new();
    let now = Instant::now();
    for _ in 0..MAX_RESTARTS_PER_MINUTE {
        budget.plan_restart(now).unwrap();
    }
    assert!(!budget.can_restart(now));

    sender
        .send(Incoming::Command(CommandMessage::Restart))
        .unwrap();
    let outcome = wait_for_manual_retry(
        &commands,
        &mut session,
        &mut reconciler,
        &mut budget,
        "restart budget exhausted",
    );
    assert_eq!(outcome, DownOutcome::ManualRetry);
    assert!(budget.can_restart(now));

    // Edits made while failed are retained for the next replay, and a
    // shutdown ends the wait.
    sender
        .send(Incoming::Command(CommandMessage::Sync {
            path: PathBuf::from("/w/a.cs"),
            text: "class A { int edited; }".into(),
            version: 7,
        }))
        .unwrap();
    sender
        .send(Incoming::Command(CommandMessage::Shutdown))
        .unwrap();
    let outcome = wait_for_manual_retry(
        &commands,
        &mut session,
        &mut reconciler,
        &mut budget,
        "restart budget exhausted",
    );
    assert_eq!(outcome, DownOutcome::Shutdown);
    let document = session.documents().get(Path::new("/w/a.cs")).unwrap();
    assert_eq!(document.version, 7);
    assert_eq!(document.text, "class A { int edited; }");
}

#[test]
fn interactive_request_cancels_inflight_pull_and_analysis_resumes_after_quiet() {
    let options = RoslynOptions::new("/w");
    let (inbound, commands) = mpsc::sync_channel::<Incoming>(8);
    let capabilities = Arc::new(RwLock::new(None));
    let mut session = test_session();
    let text = "class A {}";
    session.sync(Path::new("/w/a.cs"), text, 1);
    let now = Instant::now();
    let (pull_reply, _pull_response) = mpsc::channel();
    let pull_out = session.submit(
        RequestSpec {
            path: PathBuf::from("/w/a.cs"),
            text: text.into(),
            version: 1,
            method: LSP_METHOD_DIAGNOSTIC.into(),
            params: json!({}),
            timeout: Duration::from_secs(10),
            cancel_key: Some("diagnostics:/w/a.cs".into()),
            supersede: true,
            reply: pull_reply,
        },
        now,
    );
    let pull_id = pull_out
        .iter()
        .find_map(|message| match message {
            Message::Request { id, .. } => Some(*id),
            _ => None,
        })
        .unwrap();
    let events = Arc::new(LanguageEvents::none());
    let mut reconciler = DiagnosticsReconciler::new("csharp-test-responsive", PROVIDER);
    let mut pulls = PullSchedule::new();
    pulls.set_enabled(true);
    pulls.mark_submitted(Path::new("/w/a.cs"), now);
    let mut load = LoadState::new(0);
    let (hover_reply, hover_response) = mpsc::channel();
    let mut writer = Vec::new();
    {
        let mut worker = Worker {
            options: &options,
            commands: &commands,
            inbound: &inbound,
            capabilities: &capabilities,
            session: &mut session,
            reconciler: &mut reconciler,
            events: &events,
            load: &mut load,
        };
        // A visible count must not keep cancelling diagnostics during cold startup.
        for method in ["textDocument/codeLens", "codeLens/resolve"] {
            let (reply, _) = mpsc::channel();
            worker
                .handle_command(
                    &mut Vec::new(),
                    CommandMessage::Request(RequestSpec {
                        path: PathBuf::from("/w/a.cs"),
                        text: text.into(),
                        version: 1,
                        method: method.into(),
                        params: json!({}),
                        timeout: Duration::from_secs(5),
                        cancel_key: Some(method.into()),
                        supersede: true,
                        reply,
                    }),
                    &mut pulls,
                )
                .unwrap();
            assert!(worker.session.pending_diagnostics_pull(pull_id).is_some());
            worker.session.cancel_group(method);
        }
        let control = worker
            .handle_command(
                &mut writer,
                CommandMessage::Request(RequestSpec {
                    path: PathBuf::from("/w/a.cs"),
                    text: text.into(),
                    version: 1,
                    method: LSP_METHOD_HOVER.into(),
                    params: json!({ "position": { "line": 0, "character": 1 } }),
                    timeout: Duration::from_secs(5),
                    cancel_key: None,
                    supersede: true,
                    reply: hover_reply,
                }),
                &mut pulls,
            )
            .unwrap();
        assert!(matches!(control, CommandControl::Continue));
    }
    let mut reader = std::io::Cursor::new(writer);
    match read_message(&mut reader).unwrap() {
        Message::Notification { method, params } => {
            assert_eq!(method, LSP_METHOD_CANCEL_REQUEST);
            assert_eq!(params["id"], json!(pull_id));
        }
        other => panic!("expected cancel notification first, got {other:?}"),
    }
    let hover_id = match read_message(&mut reader).unwrap() {
        Message::Request { id, method, .. } => {
            assert_eq!(method, LSP_METHOD_HOVER);
            id
        }
        other => panic!("expected hover request, got {other:?}"),
    };
    assert!(pulls.in_flight.is_empty());
    let after = Instant::now();
    assert!(!pulls.may_pull(after), "pulls yield to interactive work");

    // The caret request completes while the pull is paused.
    {
        let mut worker = Worker {
            options: &options,
            commands: &commands,
            inbound: &inbound,
            capabilities: &capabilities,
            session: &mut session,
            reconciler: &mut reconciler,
            events: &events,
            load: &mut load,
        };
        worker
            .handle_server_message(
                &mut Vec::new(),
                Message::Response {
                    id: hover_id,
                    result: json!({ "contents": "class A" }),
                },
                &mut pulls,
            )
            .unwrap();
    }
    assert_eq!(
        hover_response
            .recv_timeout(Duration::from_secs(1))
            .unwrap()
            .unwrap()["contents"],
        "class A"
    );

    // Analysis resumes after typing quiet, requeued once for the edited file.
    let resume_at = after + DIAGNOSTIC_PULL_QUIET;
    assert!(pulls.may_pull(resume_at));
    let due = pulls.due_now(resume_at + DIAGNOSTIC_PULL_DEBOUNCE);
    assert_eq!(due, vec![PathBuf::from("/w/a.cs")]);
}

#[test]
fn newer_completion_supersedes_pending_one_and_stale_reply_is_rejected() {
    check_completion_supersession(false);
}

#[test]
fn cold_completion_supersedes_the_semantic_probe_and_drops_stale_replies() {
    check_completion_supersession(true);
}

fn check_completion_supersession(cold: bool) {
    let expected = if cold {
        LSP_METHOD_HOVER
    } else {
        LSP_METHOD_COMPLETION
    };
    let options = RoslynOptions::new("/w");
    let (inbound, commands) = mpsc::sync_channel::<Incoming>(8);
    let capabilities = Arc::new(RwLock::new(None));
    let mut session = test_session();
    let events = Arc::new(LanguageEvents::none());
    let mut reconciler = DiagnosticsReconciler::new("csharp-test-supersede", PROVIDER);
    let mut pulls = PullSchedule::new();
    let mut load = LoadState::new(0);
    let mut writer = Vec::new();
    let (first_reply, first_response) = mpsc::channel();
    let (second_reply, second_response) = mpsc::channel();
    {
        let mut worker = Worker {
            options: &options,
            commands: &commands,
            inbound: &inbound,
            capabilities: &capabilities,
            session: &mut session,
            reconciler: &mut reconciler,
            events: &events,
            load: &mut load,
        };
        if cold {
            worker
                .handle_server_message(
                    &mut writer,
                    Message::Notification {
                        method: "workspace/projectInitializationComplete".into(),
                        params: json!({}),
                    },
                    &mut pulls,
                )
                .unwrap();
        }
        worker
            .handle_command(
                &mut writer,
                CommandMessage::Request(RequestSpec {
                    path: PathBuf::from("/w/a.cs"),
                    text: "class A {}".into(),
                    version: 1,
                    method: LSP_METHOD_COMPLETION.into(),
                    params: json!({ "position": { "line": 0, "character": 1 } }),
                    timeout: Duration::from_secs(5),
                    cancel_key: Some("completion:/w/a.cs".into()),
                    supersede: true,
                    reply: first_reply,
                }),
                &mut pulls,
            )
            .unwrap();
        worker
            .handle_command(
                &mut writer,
                CommandMessage::Request(RequestSpec {
                    path: PathBuf::from("/w/a.cs"),
                    text: "class A {}".into(),
                    version: 1,
                    method: LSP_METHOD_COMPLETION.into(),
                    params: json!({ "position": { "line": 0, "character": 1 } }),
                    timeout: Duration::from_secs(5),
                    cancel_key: Some("completion:/w/a.cs".into()),
                    supersede: true,
                    reply: second_reply,
                }),
                &mut pulls,
            )
            .unwrap();
    }
    let mut reader = std::io::Cursor::new(writer);
    assert!(matches!(
        read_message(&mut reader).unwrap(),
        Message::Notification { method, .. } if method == LSP_METHOD_DID_OPEN
    ));
    let first_id = match read_message(&mut reader).unwrap() {
        Message::Request { id, method, .. } => {
            assert_eq!(method, expected);
            id
        }
        other => panic!("expected first completion, got {other:?}"),
    };
    match read_message(&mut reader).unwrap() {
        Message::Notification { method, params } => {
            assert_eq!(method, LSP_METHOD_CANCEL_REQUEST);
            assert_eq!(params["id"], json!(first_id));
        }
        other => panic!("expected cancel for superseded completion, got {other:?}"),
    }
    let second_id = match read_message(&mut reader).unwrap() {
        Message::Request { id, method, .. } => {
            assert_eq!(method, expected);
            id
        }
        other => panic!("expected second completion, got {other:?}"),
    };
    assert!(
        first_response
            .recv_timeout(Duration::from_secs(1))
            .unwrap()
            .unwrap_err()
            .contains("superseded")
    );

    // An edit before the reply makes the response stale.
    {
        let mut worker = Worker {
            options: &options,
            commands: &commands,
            inbound: &inbound,
            capabilities: &capabilities,
            session: &mut session,
            reconciler: &mut reconciler,
            events: &events,
            load: &mut load,
        };
        worker
            .handle_command(
                &mut Vec::new(),
                CommandMessage::Sync {
                    path: PathBuf::from("/w/a.cs"),
                    text: "class A { int x; }".into(),
                    version: 2,
                },
                &mut pulls,
            )
            .unwrap();
        worker
            .handle_server_message(
                &mut Vec::new(),
                Message::Response {
                    id: second_id,
                    result: json!({ "items": [{ "label": "stale" }] }),
                },
                &mut pulls,
            )
            .unwrap();
    }
    let error = second_response
        .recv_timeout(Duration::from_secs(1))
        .unwrap()
        .unwrap_err();
    assert!(error.contains("Stale"), "{error}");
}

#[test]
fn listener_sink_reports_restart_attempts_and_goes_quiet_after_deactivate() {
    let recorder = RecordingListener::new();
    let events = LanguageEvents::new(Some(recorder.clone()));
    events.status(STATE_LOADING, "/w/Demo.csproj", 0, 0);
    events.status(STATE_RESTARTING, "Roslyn exited", 1, 2);
    events.status(STATE_FAILED, "Roslyn exited", 3, 0);
    assert_eq!(
        recorder.statuses(),
        vec![
            ("loading".into(), "/w/Demo.csproj".into(), 0, 0),
            ("restarting".into(), "Roslyn exited".into(), 1, 2),
            ("failed".into(), "Roslyn exited".into(), 3, 0),
        ]
    );
    events.deactivate();
    events.status(STATE_LOADING, "late", 0, 0);
    events.diagnostics("/w/a.cs".into(), 1, Vec::new());
    assert_eq!(recorder.statuses().len(), 3);
    assert!(recorder.diagnostics().is_empty());
}

#[test]
fn did_change_edits_coalesce_until_debounce_or_dependent_request_and_drop_on_close() {
    let options = RoslynOptions::new("/w");
    let (inbound, commands) = mpsc::sync_channel(16);
    let capabilities = Arc::new(RwLock::new(None));
    let mut session = test_session();
    let mut reconciler = DiagnosticsReconciler::new("csharp-test-coalesce", PROVIDER);
    let mut pulls = PullSchedule::new();
    let events = Arc::new(LanguageEvents::none());
    let mut load = LoadState::new(0);
    let path_a = PathBuf::from("/w/A.cs");
    let path_b = PathBuf::from("/w/B.cs");

    // 1. Opening a document sends `didOpen` immediately.
    let mut writer = Vec::new();
    {
        let mut worker = Worker {
            options: &options,
            commands: &commands,
            inbound: &inbound,
            capabilities: &capabilities,
            session: &mut session,
            reconciler: &mut reconciler,
            events: &events,
            load: &mut load,
        };
        worker
            .handle_command(
                &mut writer,
                CommandMessage::Sync {
                    path: path_a.clone(),
                    text: "class A { int x = 1; }".into(),
                    version: 1,
                },
                &mut pulls,
            )
            .unwrap();
        worker
            .handle_command(
                &mut writer,
                CommandMessage::Sync {
                    path: path_b.clone(),
                    text: "class B { }".into(),
                    version: 1,
                },
                &mut pulls,
            )
            .unwrap();
    }
    let mut reader = std::io::Cursor::new(writer);
    match read_message(&mut reader).unwrap() {
        Message::Notification { method, .. } => assert_eq!(method, LSP_METHOD_DID_OPEN),
        other => panic!("expected didOpen for A, got {other:?}"),
    }
    match read_message(&mut reader).unwrap() {
        Message::Notification { method, .. } => assert_eq!(method, LSP_METHOD_DID_OPEN),
        other => panic!("expected didOpen for B, got {other:?}"),
    }

    // 2. Rapid edits coalesce in memory; nothing goes on the wire until flush.
    let start = Instant::now();
    let (m2, u2) = session.sync_coalesced(&path_a, "class A { int x = 12; }", 2, start);
    let (m3, u3) = session.sync_coalesced(
        &path_a,
        "class A { int x = 123; }",
        3,
        start + Duration::from_millis(40),
    );
    let (m4, u4) = session.sync_coalesced(
        &path_a,
        "class A { int x = 1234; }",
        4,
        start + Duration::from_millis(80),
    );
    assert!(m2.is_empty() && m3.is_empty() && m4.is_empty());
    assert!(u2 && u3 && u4);
    assert_eq!(session.documents().get(&path_a).unwrap().version, 4);
    assert!(session.next_deadline().is_some());
    assert!(
        session
            .flush_due_changes(
                start + Duration::from_millis(80) + DID_CHANGE_DEBOUNCE - Duration::from_millis(1)
            )
            .is_empty()
    );

    let flushed =
        session.flush_due_changes(start + Duration::from_millis(80) + DID_CHANGE_DEBOUNCE);
    assert_eq!(flushed.len(), 1, "{flushed:?}");
    match &flushed[0] {
        Message::Notification { method, params } => {
            assert_eq!(method, LSP_METHOD_DID_CHANGE);
            assert_eq!(params["textDocument"]["version"], 4);
            // Incremental diff from v1 ("... = 1; }") to v4 ("... = 1234; }").
            assert_eq!(params["contentChanges"][0]["text"], "234");
        }
        other => panic!("expected coalesced didChange, got {other:?}"),
    }
    assert!(session.next_deadline().is_none());

    // Continuous typing cannot starve past DID_CHANGE_MAX_DELAY.
    let burst = Instant::now();
    session.sync_coalesced(&path_a, "class A { int x = 12345; }", 5, burst);
    session.sync_coalesced(
        &path_a,
        "class A { int x = 123456; }",
        6,
        burst + DID_CHANGE_MAX_DELAY - Duration::from_millis(10),
    );
    let capped = session.flush_due_changes(burst + DID_CHANGE_MAX_DELAY);
    assert_eq!(capped.len(), 1);

    // 3. Any interactive request immediately flushes ALL pending edits (even in other files).
    let t_req = Instant::now();
    session.sync_coalesced(&path_a, "class A { int y = 1; }", 7, t_req);
    session.sync_coalesced(&path_b, "class B { int z; }", 2, t_req);
    let (reply, _rx) = mpsc::channel();
    let submitted = session.submit(
        RequestSpec {
            path: path_b.clone(),
            text: "class B { int z; }".into(),
            version: 2,
            method: LSP_METHOD_HOVER.into(),
            params: json!({ "position": { "line": 0, "character": 6 } }),
            timeout: Duration::from_secs(5),
            cancel_key: None,
            supersede: true,
            reply,
        },
        t_req,
    );
    let methods: Vec<&str> = submitted
        .iter()
        .map(|m| match m {
            Message::Notification { method, .. } | Message::Request { method, .. } => {
                method.as_str()
            }
            _ => "",
        })
        .collect();
    assert_eq!(
        methods,
        vec![
            LSP_METHOD_DID_CHANGE,
            LSP_METHOD_DID_CHANGE,
            LSP_METHOD_HOVER
        ]
    );
    assert!(
        session
            .flush_due_changes(t_req + DID_CHANGE_MAX_DELAY)
            .is_empty()
    );

    // 4. Closing a document discards its buffered edit and emits only `didClose`.
    let t_close = Instant::now();
    session.sync_coalesced(&path_a, "class A { int discarded; }", 8, t_close);
    let closed = session.close(&path_a);
    assert_eq!(closed.len(), 1);
    match &closed[0] {
        Message::Notification { method, .. } => assert_eq!(method, LSP_METHOD_DID_CLOSE),
        other => panic!("expected didClose only, got {other:?}"),
    }
    assert!(
        session
            .flush_due_changes(t_close + DID_CHANGE_MAX_DELAY)
            .is_empty()
    );
}
