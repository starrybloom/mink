use mink_lsp::csharp::diagnostics::{
    DiagnosticsReconciler, DiagnosticsSummary, ReportRejection, dispatch_server_state,
};
use mink_lsp::csharp::requests::{Diagnostic, Position, Range, file_uri};
use mink_lsp::csharp::session::{PullAnswer, PullPublish, SessionNotification};
use mink_runtime::events::{Event, LspServerState, subscribe, unsubscribe};
use serde_json::{Value, json};
use std::path::Path;
use std::sync::{Arc, Mutex};

fn diagnostic(severity: Option<u32>, message: &str) -> Diagnostic {
    Diagnostic {
        range: Range::new(Position::new(0, 0), Position::new(0, 1)),
        severity,
        code: None,
        source: None,
        message: message.to_string(),
        related_information: None,
    }
}

fn capture() -> (Arc<Mutex<Vec<Event>>>, u64) {
    let events = Arc::new(Mutex::new(Vec::new()));
    let sink = Arc::clone(&events);
    let id = subscribe(move |event| {
        sink.lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
            .push(event.clone());
    });
    (events, id)
}

fn diagnostics_events(events: &Arc<Mutex<Vec<Event>>>, language: &str) -> Vec<(String, u32, u32)> {
    events
        .lock()
        .unwrap_or_else(|poisoned| poisoned.into_inner())
        .iter()
        .filter_map(|event| match event {
            Event::LspDiagnosticsUpdated(payload) if payload.language == language => Some((
                payload.uri.clone(),
                payload.error_count,
                payload.warning_count,
            )),
            _ => None,
        })
        .collect()
}

#[test]
fn push_reports_fold_per_provider_and_empty_report_clears_only_that_provider() {
    let language = "csharp-test-push-fold";
    let (events, subscription) = capture();
    let mut reconciler = DiagnosticsReconciler::new(language, "roslyn");
    let uri = "file:///w/a.cs";
    reconciler.open_document(uri, Some(2));

    let summary = reconciler
        .reconcile(
            uri,
            Some(2),
            &[diagnostic(Some(1), "err"), diagnostic(Some(2), "warn")],
        )
        .unwrap();
    assert_eq!(
        summary,
        DiagnosticsSummary {
            error_count: 1,
            warning_count: 1
        }
    );
    assert_eq!(
        diagnostics_events(&events, language),
        vec![(uri.to_string(), 1, 1)]
    );

    // A second provider adds to the aggregate without touching Roslyn's entries.
    let summary = reconciler
        .reconcile_with_provider("cspell", uri, Some(2), &[diagnostic(Some(2), "typo")])
        .unwrap();
    assert_eq!(
        summary,
        DiagnosticsSummary {
            error_count: 1,
            warning_count: 2
        }
    );
    assert_eq!(reconciler.diagnostics_for(uri, "roslyn").len(), 2);

    // An empty report clears only the reporting provider.
    let summary = reconciler.reconcile(uri, Some(2), &[]).unwrap();
    assert_eq!(
        summary,
        DiagnosticsSummary {
            error_count: 0,
            warning_count: 1
        }
    );
    assert!(reconciler.diagnostics_for(uri, "roslyn").is_empty());
    assert_eq!(reconciler.diagnostics_for(uri, "cspell").len(), 1);
    assert_eq!(
        diagnostics_events(&events, language).last().cloned(),
        Some((uri.to_string(), 0, 1))
    );

    let summary = reconciler
        .reconcile_with_provider("cspell", uri, Some(2), &[])
        .unwrap();
    assert_eq!(summary, DiagnosticsSummary::default());
    assert_eq!(reconciler.summary_for(uri), DiagnosticsSummary::default());
    unsubscribe(subscription);
}

#[test]
fn pull_reports_publish_primary_and_related_documents() {
    let language = "csharp-test-pull-fold";
    let (events, subscription) = capture();
    let mut reconciler = DiagnosticsReconciler::new(language, "roslyn");
    let primary = "file:///w/a.cs";
    let related = "file:///w/b.cs";
    reconciler.open_document(primary, Some(1));
    reconciler.open_document(related, Some(1));

    let answer = PullAnswer {
        primary: Path::new("/w/a.cs").to_path_buf(),
        reports: vec![
            PullPublish {
                path: Path::new("/w/a.cs").to_path_buf(),
                version: Some(1),
                diagnostics: vec![diagnostic(Some(1), "boom")],
            },
            PullPublish {
                path: Path::new("/w/b.cs").to_path_buf(),
                version: Some(1),
                diagnostics: vec![diagnostic(Some(2), "warn")],
            },
        ],
    };
    let results = reconciler.apply_pull(&answer);
    assert_eq!(results.len(), 2);
    assert!(results.iter().all(Result::is_ok));
    assert_eq!(
        diagnostics_events(&events, language),
        vec![(primary.to_string(), 1, 0), (related.to_string(), 0, 1)]
    );
    unsubscribe(subscription);
}

#[test]
fn stale_and_closed_reports_are_rejected_without_dispatch() {
    let language = "csharp-test-reject";
    let (events, subscription) = capture();
    let mut reconciler = DiagnosticsReconciler::new(language, "roslyn");
    let uri = "file:///w/a.cs";
    reconciler.open_document(uri, Some(3));

    assert_eq!(
        reconciler.reconcile(uri, Some(2), &[diagnostic(Some(1), "old")]),
        Err(ReportRejection::Stale {
            report_version: 2,
            current_version: 3
        })
    );
    assert_eq!(reconciler.summary_for(uri), DiagnosticsSummary::default());
    assert!(diagnostics_events(&events, language).is_empty());

    // Closing clears entries and emits a zero count once.
    reconciler
        .reconcile(uri, Some(3), &[diagnostic(Some(1), "current")])
        .unwrap();
    let closed = reconciler.close_document(uri).expect("tracked doc clears");
    assert_eq!(closed, DiagnosticsSummary::default());
    assert_eq!(
        reconciler.reconcile(uri, Some(3), &[diagnostic(Some(1), "late")]),
        Err(ReportRejection::Closed)
    );
    assert_eq!(
        diagnostics_events(&events, language),
        vec![(uri.to_string(), 1, 0), (uri.to_string(), 0, 0),]
    );
    // Reopening accepts reports again, starting from a clean slate.
    reconciler.open_document(uri, Some(1));
    assert!(reconciler.reconcile(uri, Some(1), &[]).is_ok());
    unsubscribe(subscription);
}

#[test]
fn push_notification_folds_into_reconciler() {
    let language = "csharp-test-notification";
    let (events, subscription) = capture();
    let mut reconciler = DiagnosticsReconciler::new(language, "roslyn");
    let path = Path::new("/w/a.cs");
    reconciler.open_document(&file_uri(path), Some(1));
    let notification = SessionNotification::Diagnostics {
        path: path.to_path_buf(),
        version: Some(1),
        diagnostics: vec![diagnostic(Some(2), "unused")],
    };
    let result = reconciler.apply_push(&notification).unwrap().unwrap();
    assert_eq!(result.warning_count, 1);
    assert_eq!(
        diagnostics_events(&events, language),
        vec![(file_uri(path), 0, 1)]
    );
    unsubscribe(subscription);
}

#[test]
fn server_state_transitions_are_dispatched() {
    let language = "csharp-test-state";
    let (events, subscription) = capture();
    dispatch_server_state(language, LspServerState::Starting);
    dispatch_server_state(language, LspServerState::Running);
    dispatch_server_state(
        language,
        LspServerState::Failed {
            reason: "boom".into(),
        },
    );
    dispatch_server_state(language, LspServerState::Stopped);
    let states: Vec<LspServerState> = events
        .lock()
        .unwrap()
        .iter()
        .filter_map(|event| match event {
            Event::LspServerStateChanged(payload) if payload.language == language => {
                Some(payload.state.clone())
            }
            _ => None,
        })
        .collect();
    assert_eq!(
        states,
        vec![
            LspServerState::Starting,
            LspServerState::Running,
            LspServerState::Failed {
                reason: "boom".into()
            },
            LspServerState::Stopped,
        ]
    );
    unsubscribe(subscription);
}

struct RecordingListener {
    events: Mutex<Vec<ListenerEvent>>,
}

#[derive(Debug, Clone, PartialEq, Eq)]
enum ListenerEvent {
    Status(String, String, u32, u32),
    Diagnostics(
        String,
        i64,
        Vec<mink_lsp::csharp::listener::LanguageDiagnostic>,
    ),
}

impl RecordingListener {
    fn new() -> Arc<Self> {
        Arc::new(Self {
            events: Mutex::new(Vec::new()),
        })
    }

    fn diagnostics(
        &self,
    ) -> Vec<(
        String,
        i64,
        Vec<mink_lsp::csharp::listener::LanguageDiagnostic>,
    )> {
        self.events
            .lock()
            .unwrap()
            .iter()
            .filter_map(|event| match event {
                ListenerEvent::Diagnostics(path, version, items) => {
                    Some((path.clone(), *version, items.clone()))
                }
                ListenerEvent::Status(..) => None,
            })
            .collect()
    }
}

impl mink_lsp::csharp::listener::LanguageListener for RecordingListener {
    fn status(&self, state: String, detail: String, attempt: u32, delay_seconds: u32) {
        self.events.lock().unwrap().push(ListenerEvent::Status(
            state,
            detail,
            attempt,
            delay_seconds,
        ));
    }

    fn diagnostics(
        &self,
        path: String,
        version: i64,
        items: Vec<mink_lsp::csharp::listener::LanguageDiagnostic>,
    ) {
        self.events
            .lock()
            .unwrap()
            .push(ListenerEvent::Diagnostics(path, version, items));
    }
}

fn ranged(severity: Option<u32>, code: Option<Value>, message: &str, range: Range) -> Diagnostic {
    Diagnostic {
        range,
        severity,
        code,
        source: None,
        message: message.to_string(),
        related_information: None,
    }
}

#[test]
fn listener_receives_push_and_pull_diagnostics_with_unicode_ranges() {
    use mink_lsp::csharp::listener::LanguageEvents;

    let language = "csharp-test-listener-modes";
    let recorder = RecordingListener::new();
    let events = Arc::new(LanguageEvents::new(Some(recorder.clone())));
    let mut reconciler =
        DiagnosticsReconciler::new(language, "roslyn").with_events(Arc::clone(&events));
    let uri = file_uri(Path::new("/w/😀.cs"));
    let path = "/w/😀.cs";
    reconciler.open_document(&uri, Some(4));

    // Push diagnostics: code, severity strings, zero-based UTF-16 ranges.
    let range = Range::new(Position::new(1, 2), Position::new(3, 5));
    let diagnostics = vec![
        ranged(Some(1), Some(json!("CS0103")), "missing name", range),
        ranged(
            Some(2),
            Some(json!(8012)),
            "unused",
            Range::new(Position::new(0, 0), Position::new(0, 4)),
        ),
        ranged(
            Some(4),
            None,
            "hint",
            Range::new(Position::new(4, 0), Position::new(4, 1)),
        ),
    ];
    let notification = SessionNotification::Diagnostics {
        path: Path::new(path).to_path_buf(),
        version: Some(4),
        diagnostics,
    };
    reconciler.apply_push(&notification).unwrap().unwrap();
    let events_now = recorder.diagnostics();
    assert_eq!(events_now.len(), 1);
    assert_eq!(events_now[0].0, path);
    assert_eq!(events_now[0].1, 4);
    let items = &events_now[0].2;
    assert_eq!(items.len(), 3);
    assert_eq!(items[0].code, "CS0103");
    assert_eq!(items[0].message, "missing name");
    assert_eq!(items[0].severity, "error");
    assert_eq!((items[0].start_line, items[0].start_column), (1, 2));
    assert_eq!((items[0].end_line, items[0].end_column), (3, 5));
    assert_eq!(items[1].code, "8012");
    assert_eq!(items[1].severity, "warning");
    assert_eq!(items[2].code, "");
    assert_eq!(items[2].severity, "hint");

    // Empty push clears the listener's provider entries.
    let empty = SessionNotification::Diagnostics {
        path: Path::new(path).to_path_buf(),
        version: Some(4),
        diagnostics: vec![],
    };
    reconciler.apply_push(&empty).unwrap().unwrap();
    let events_now = recorder.diagnostics();
    assert_eq!(events_now.len(), 2);
    assert!(events_now[1].2.is_empty());
    assert_eq!(events_now[1].1, 4);

    // Pull diagnostics deliver through the same listener path.
    let pull = PullPublish {
        path: Path::new(path).to_path_buf(),
        version: Some(5),
        diagnostics: vec![ranged(
            Some(1),
            Some(json!("CS1002")),
            "semicolon expected",
            range,
        )],
    };
    reconciler.apply_pull_report("roslyn", &pull).unwrap();
    let events_now = recorder.diagnostics();
    assert_eq!(events_now.len(), 3);
    assert_eq!(events_now[2].1, 5);
    assert_eq!(events_now[2].2[0].code, "CS1002");

    // A stale response never reaches the listener.
    let stale = PullPublish {
        path: Path::new(path).to_path_buf(),
        version: Some(4),
        diagnostics: vec![],
    };
    assert!(matches!(
        reconciler.apply_pull_report("roslyn", &stale),
        Err(ReportRejection::Stale { .. })
    ));
    assert_eq!(recorder.diagnostics().len(), 3);
}

#[test]
fn closing_and_disabling_remove_reports_from_the_listener() {
    use mink_lsp::csharp::listener::LanguageEvents;

    let recorder = RecordingListener::new();
    let events = Arc::new(LanguageEvents::new(Some(recorder.clone())));
    let mut reconciler = DiagnosticsReconciler::new("csharp-test-listener-clear", "roslyn")
        .with_events(Arc::clone(&events));
    let uri_a = file_uri(Path::new("/w/a.cs"));
    let uri_b = file_uri(Path::new("/w/b.cs"));
    reconciler.open_document(&uri_a, Some(2));
    reconciler.open_document(&uri_b, Some(3));

    let range = Range::new(Position::new(0, 0), Position::new(0, 1));
    reconciler
        .reconcile(&uri_a, Some(2), &[ranged(Some(1), None, "a", range)])
        .unwrap();
    reconciler
        .reconcile(&uri_b, Some(3), &[ranged(Some(1), None, "b", range)])
        .unwrap();
    assert_eq!(recorder.diagnostics().len(), 2);

    // Closing one document clears only that path, with its last version.
    let summary = reconciler.close_document(&uri_a).unwrap();
    assert_eq!(summary, DiagnosticsSummary::default());
    let recorded = recorder.diagnostics();
    assert_eq!(recorded.len(), 3);
    assert_eq!(recorded[2].0, "/w/a.cs");
    assert_eq!(recorded[2].1, 2);
    assert!(recorded[2].2.is_empty());

    // Disabling the service removes the remaining reports for the provider.
    assert_eq!(reconciler.remove_provider("roslyn"), 1);
    let recorded = recorder.diagnostics();
    assert_eq!(recorded.len(), 4);
    assert_eq!(recorded[3].0, "/w/b.cs");
    assert_eq!(recorded[3].1, 3);
    assert!(recorded[3].2.is_empty());
    assert!(reconciler.diagnostics_for(&uri_b, "roslyn").is_empty());

    // Deactivating the sink drops late callbacks from a stopped session.
    events.deactivate();
    reconciler
        .reconcile(&uri_b, Some(3), &[ranged(Some(1), None, "late", range)])
        .unwrap();
    assert_eq!(recorder.diagnostics().len(), 4);
}
