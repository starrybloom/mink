use mink_lsp::roslyn::diagnostics::{
    DiagnosticsReconciler, DiagnosticsSummary, ReportRejection, dispatch_server_state,
};
use mink_lsp::roslyn::requests::{Diagnostic, Position, Range, file_uri};
use mink_lsp::roslyn::session::{PullAnswer, PullPublish, SessionNotification};
use mink_runtime::events::{Event, LspServerState, subscribe, unsubscribe};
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

fn diagnostics_events(
    events: &Arc<Mutex<Vec<Event>>>,
    language: &str,
) -> Vec<(String, u32, u32)> {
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
