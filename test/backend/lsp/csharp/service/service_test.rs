use mink_lsp::csharp::completion::CompletionReason;
use mink_lsp::csharp::listener::{LanguageDiagnostic, LanguageListener};
use mink_lsp::csharp::service::{CSharpSession, LspError, accepted_sync_version};
use std::future::Future;
use std::path::Path;
use std::path::PathBuf;
use std::sync::{Arc, Condvar, Mutex};
use std::task::{Context, Poll, Waker};
use std::time::Duration;

#[derive(Debug, Clone, PartialEq, Eq)]
struct Status {
    state: String,
    detail: String,
    attempt: u32,
    delay: u32,
}

#[derive(Default)]
struct Recorder {
    statuses: Mutex<Vec<Status>>,
    diagnostics: Mutex<Vec<(String, i64, Vec<LanguageDiagnostic>)>>,
    changed: Condvar,
}

impl Recorder {
    fn new() -> Arc<Self> {
        Arc::new(Self::default())
    }

    fn wait_for_state(&self, wanted: &str) -> Vec<Status> {
        self.wait_until(|statuses| statuses.iter().any(|status| status.state == wanted))
    }

    fn wait_until(&self, predicate: impl Fn(&[Status]) -> bool) -> Vec<Status> {
        let guard = self.statuses.lock().unwrap();
        let (guard, _) = self
            .changed
            .wait_timeout_while(guard, Duration::from_secs(10), |statuses| {
                !predicate(statuses)
            })
            .unwrap();
        assert!(
            predicate(&guard),
            "timed out waiting for status; saw {guard:?}"
        );
        guard.clone()
    }
}

impl LanguageListener for Recorder {
    fn status(&self, state: String, detail: String, attempt: u32, delay_seconds: u32) {
        self.statuses.lock().unwrap().push(Status {
            state,
            detail,
            attempt,
            delay: delay_seconds,
        });
        self.changed.notify_all();
    }

    fn diagnostics(&self, path: String, version: i64, items: Vec<LanguageDiagnostic>) {
        self.diagnostics
            .lock()
            .unwrap()
            .push((path, version, items));
        self.changed.notify_all();
    }
}

fn temp_workspace(label: &str) -> PathBuf {
    use std::sync::atomic::{AtomicU64, Ordering};
    static COUNTER: AtomicU64 = AtomicU64::new(0);
    let unique = COUNTER.fetch_add(1, Ordering::Relaxed);
    let dir = std::env::temp_dir().join(format!(
        "mink-lsp-service-{label}-{}-{unique}",
        std::process::id()
    ));
    std::fs::create_dir_all(&dir).unwrap();
    dir
}

fn block_on<F: Future>(future: F) -> F::Output {
    let mut future = std::pin::pin!(future);
    let mut context = Context::from_waker(Waker::noop());
    loop {
        if let Poll::Ready(output) = future.as_mut().poll(&mut context) {
            return output;
        }
        std::thread::yield_now();
    }
}

#[test]
fn sync_version_rules_normalize_and_ignore_stale_or_same_version() {
    assert_eq!(accepted_sync_version(None, 0), Some(1));
    assert_eq!(accepted_sync_version(None, -4), Some(1));
    assert_eq!(accepted_sync_version(None, 5), Some(5));
    assert_eq!(accepted_sync_version(Some(5), 4), None);
    assert_eq!(accepted_sync_version(Some(5), 5), None);
    assert_eq!(accepted_sync_version(Some(5), 6), Some(6));
}

#[test]
fn open_project_reports_loading_and_load_failed_while_keeps_editing_available() {
    let root = temp_workspace("missing");
    let recorder = Recorder::new();
    let listener: Arc<dyn LanguageListener> = recorder.clone();
    let session = CSharpSession::open_project(
        root.to_string_lossy().into_owned(),
        None,
        Some("Missing.csproj".into()),
        listener,
    )
    .expect("session starts even when the project cannot load");

    let statuses = recorder.wait_for_state("loadFailed");
    let loading = statuses
        .iter()
        .find(|status| status.state == "loading")
        .expect("loading precedes loadFailed");
    assert!(loading.detail.contains("Missing.csproj"), "{loading:?}");
    let failed = statuses
        .iter()
        .find(|status| status.state == "loadFailed")
        .unwrap();
    assert!(failed.detail.contains("Project not found"), "{failed:?}");
    assert_eq!((failed.attempt, failed.delay), (0, 0));

    // Syncing the unsaved C# buffer (including version 0 normalization and
    // .csx scripts) stays accepted while the project is failed.
    session
        .sync_document("/w/A.cs".into(), "class A {}".into(), 0)
        .unwrap();
    session
        .sync_document("/w/A.cs".into(), "stale".into(), 0)
        .unwrap();
    session
        .sync_document("/w/app.csx".into(), "1 + 1".into(), 1)
        .unwrap();
    // Another language's buffer is isolated and never tracked.
    session
        .sync_document("/w/notes.txt".into(), "not C#".into(), 1)
        .unwrap();

    let error =
        block_on(session.completion("/w/notes.txt".into(), 0, 0, CompletionReason::Explicit))
            .unwrap_err();
    assert!(
        matches!(error, LspError::InvalidDocument { .. }),
        "{error:?}"
    );
    let error =
        block_on(session.completion("/w/unknown.cs".into(), 0, 0, CompletionReason::Explicit))
            .unwrap_err();
    assert!(
        matches!(error, LspError::InvalidDocument { .. }),
        "{error:?}"
    );

    // Tracked C# buffers reach the failed worker and get its unavailable error
    // (not InvalidDocument), proving the snapshot survived the normalized sync.
    let error = block_on(session.completion("/w/A.cs".into(), 0, 0, CompletionReason::Explicit))
        .unwrap_err();
    assert!(matches!(error, LspError::RequestFailed { .. }), "{error:?}");
    assert!(error.to_string().contains("unavailable"), "{error}");
    let error = block_on(session.completion("/w/app.csx".into(), 0, 0, CompletionReason::Explicit))
        .unwrap_err();
    assert!(matches!(error, LspError::RequestFailed { .. }), "{error:?}");

    // Closing drops the snapshot so later requests cannot use it.
    session.close_document("/w/A.cs".into()).unwrap();
    let error = block_on(session.completion("/w/A.cs".into(), 0, 0, CompletionReason::Explicit))
        .unwrap_err();
    assert!(
        matches!(error, LspError::InvalidDocument { .. }),
        "{error:?}"
    );

    drop(session);
    std::fs::remove_dir_all(root).unwrap();
}

#[test]
fn open_project_rejects_unsupported_selection_through_load_failed() {
    let root = temp_workspace("unsupported");
    std::fs::write(root.join("notes.txt"), "x").unwrap();
    let recorder = Recorder::new();
    let listener: Arc<dyn LanguageListener> = recorder.clone();
    let session = CSharpSession::open_project(
        root.to_string_lossy().into_owned(),
        None,
        Some("notes.txt".into()),
        listener,
    )
    .expect("unsupported selection is reported through the listener");
    let statuses = recorder.wait_for_state("loadFailed");
    let failed = statuses
        .iter()
        .find(|status| status.state == "loadFailed")
        .unwrap();
    assert!(
        failed.detail.contains("Unsupported project or solution"),
        "{failed:?}"
    );
    drop(session);
    std::fs::remove_dir_all(root).unwrap();
}

#[cfg(unix)]
#[test]
fn worker_reports_restarting_after_crash_and_closing_cancels_countdown() {
    use std::os::unix::fs::PermissionsExt;
    use std::time::Instant;

    let root = temp_workspace("crash-root");
    let roslyn = temp_workspace("crash-roslyn");
    let script = roslyn.join("roslyn-language-server");
    std::fs::write(&script, "#!/bin/sh\nexit 1\n").unwrap();
    let mut permissions = std::fs::metadata(&script).unwrap().permissions();
    permissions.set_mode(0o755);
    std::fs::set_permissions(&script, permissions).unwrap();

    let recorder = Recorder::new();
    let listener: Arc<dyn LanguageListener> = recorder.clone();
    let session = CSharpSession::open_project(
        root.to_string_lossy().into_owned(),
        Some(roslyn.to_string_lossy().into_owned()),
        None,
        listener,
    )
    .expect("session starts");

    let statuses = recorder.wait_for_state("restarting");
    let loading = statuses
        .iter()
        .find(|status| status.state == "loading")
        .expect("loading first");
    assert_eq!((loading.attempt, loading.delay), (0, 0));
    let restarting = statuses
        .iter()
        .find(|status| status.state == "restarting")
        .unwrap();
    assert_eq!(restarting.attempt, 1, "{restarting:?}");
    assert_eq!(restarting.delay, 1, "{restarting:?}");
    assert!(!restarting.detail.is_empty(), "{restarting:?}");

    // Dropping the session (closing the workspace) cancels the pending
    // restart countdown instead of waiting it out or spawning again.
    let dropped_at = Instant::now();
    drop(session);
    assert!(
        dropped_at.elapsed() < Duration::from_millis(800),
        "shutdown waited through the countdown: {:?}",
        dropped_at.elapsed()
    );
    std::thread::sleep(Duration::from_millis(150));
    let statuses = recorder.statuses.lock().unwrap();
    assert_eq!(
        statuses
            .iter()
            .filter(|status| status.state == "restarting")
            .count(),
        1,
        "{statuses:?}"
    );
    assert!(
        !statuses
            .iter()
            .any(|status| status.state == "loading" && status.attempt == 1),
        "a cancelled restart must not start another attempt: {statuses:?}"
    );

    std::fs::remove_dir_all(root).unwrap();
    std::fs::remove_dir_all(roslyn).unwrap();
}

#[cfg(unix)]
#[test]
fn crashed_worker_waits_out_the_countdown_before_the_next_attempt() {
    use std::os::unix::fs::PermissionsExt;
    use std::time::Instant;

    let root = temp_workspace("restart-root");
    let roslyn = temp_workspace("restart-roslyn");
    let script = roslyn.join("roslyn-language-server");
    let count_file = roslyn.join("invocations");
    std::fs::write(
        &script,
        "#!/bin/sh\ndir=\"$(dirname \"$0\")\"\ncount=$(cat \"$dir/invocations\" 2>/dev/null || echo 0)\ncount=$((count+1))\necho \"$count\" > \"$dir/invocations\"\nexit 1\n",
    )
    .unwrap();
    let mut permissions = std::fs::metadata(&script).unwrap().permissions();
    permissions.set_mode(0o755);
    std::fs::set_permissions(&script, permissions).unwrap();

    let recorder = Recorder::new();
    let listener: Arc<dyn LanguageListener> = recorder.clone();
    let session = CSharpSession::open_project(
        root.to_string_lossy().into_owned(),
        Some(roslyn.to_string_lossy().into_owned()),
        None,
        listener,
    )
    .expect("session starts");

    recorder.wait_for_state("restarting");
    let restarted_at = Instant::now();
    let statuses = recorder.wait_until(|statuses| {
        statuses
            .iter()
            .any(|status| status.state == "loading" && status.attempt == 1)
    });
    assert!(
        restarted_at.elapsed() >= Duration::from_millis(900),
        "the first restart must wait its 1s countdown: {:?}",
        restarted_at.elapsed()
    );
    let loading = statuses
        .iter()
        .find(|status| status.state == "loading" && status.attempt == 1)
        .unwrap();
    assert_eq!((loading.attempt, loading.delay), (1, 0));

    // The second failure schedules attempt 2 with a 2s countdown; dropping
    // during that countdown prevents a third spawn.
    let statuses = recorder.wait_until(|statuses| {
        statuses
            .iter()
            .any(|status| status.state == "restarting" && status.attempt == 2)
    });
    let second = statuses
        .iter()
        .find(|status| status.state == "restarting" && status.attempt == 2)
        .unwrap();
    assert_eq!(second.delay, 2, "{second:?}");
    drop(session);
    std::thread::sleep(Duration::from_millis(150));
    let invocations = std::fs::read_to_string(&count_file).unwrap_or_default();
    assert_eq!(invocations.trim(), "2", "no third attempt after close");

    std::fs::remove_dir_all(root).unwrap();
    std::fs::remove_dir_all(roslyn).unwrap();
}

#[test]
fn signature_help_honors_utf16_offsets_and_per_overload_parameters() {
    use mink_lsp::csharp::signature::parse_signature_help;
    use serde_json::json;

    let help = parse_signature_help(&json!({
        "activeSignature": 1,
        "activeParameter": 0,
        "signatures": [
            {"label":"F(int a)", "parameters":[{"label":"int a"}]},
            {"label":"F(😀, int b)", "activeParameter":1, "parameters":[{"label":[2,4]}, {"label":[6,11]}]},
            {"label":"F(😀)", "parameters":[{"label":[3,4]}]}
        ]
    })).unwrap();
    assert_eq!(help.selected, 1);
    assert_eq!(help.signatures[0].parameter, "int a");
    assert_eq!(help.signatures[1].parameter, "int b");
    assert_eq!(help.signatures[2].before, "F(😀)");
    assert!(parse_signature_help(&json!(null)).is_none());
}

// ---------------------------------------------------------------------------
// Milestone 14 session entry points: code actions, rename and formatting.
// ---------------------------------------------------------------------------

fn milestone14_session(label: &str) -> (Arc<CSharpSession>, Arc<Recorder>, PathBuf) {
    let root = temp_workspace(label);
    let recorder = Recorder::new();
    let listener: Arc<dyn LanguageListener> = recorder.clone();
    let session = CSharpSession::open_project(
        root.to_string_lossy().into_owned(),
        None,
        Some("Missing.csproj".into()),
        listener,
    )
    .expect("session starts even when the project cannot load");
    recorder.wait_for_state("loadFailed");
    (session, recorder, root)
}

fn formatting_fixture(name: &str) -> PathBuf {
    Path::new(env!("CARGO_MANIFEST_DIR"))
        .join("../../../test/backend/lsp/csharp/formatting/fixtures")
        .join(name)
}

#[test]
fn format_document_formats_the_synced_buffer_without_touching_disk() {
    use mink_lsp::csharp::formatting::FormatError;

    let (session, _recorder, root) = milestone14_session("format-ok");
    let document = root.join("A.cs");

    // The disk file intentionally differs from the synced buffer: formatting
    // must pipe the buffer and never read or write the file.
    std::fs::write(&document, "SHOULD NOT CHANGE\n").unwrap();
    let buffer = "class A {\n\tint X;\n}\n";
    session
        .sync_document(
            document.to_string_lossy().into_owned(),
            buffer.into(),
            1,
        )
        .unwrap();

    let result = block_on(session.format_document(
        document.to_string_lossy().into_owned(),
        Some(formatting_fixture("default").to_string_lossy().into_owned()),
    ))
    .unwrap();
    assert!(result.changed, "tab-expanding fixture must report a change");
    assert_eq!(result.edits.len(), 1, "one undoable edit: {result:?}");
    assert_eq!(
        std::fs::read_to_string(&document).unwrap(),
        "SHOULD NOT CHANGE\n",
        "formatting must never write to disk"
    );

    // Already-canonical input is a no-op and keeps history unchanged.
    let canonical = "class A {\n    int X;\n}\n";
    session
        .sync_document(
            document.to_string_lossy().into_owned(),
            canonical.into(),
            2,
        )
        .unwrap();
    let result = block_on(session.format_document(
        document.to_string_lossy().into_owned(),
        Some(formatting_fixture("default").to_string_lossy().into_owned()),
    ))
    .unwrap();
    assert!(!result.changed && result.edits.is_empty());

    drop(session);
    std::fs::remove_dir_all(root).unwrap();

    // Unsynced documents keep their buffer and explain the outcome.
    let (session, _recorder, root) = milestone14_session("format-missing");
    let error = block_on(session.format_document(format!("{}/B.cs", root.display()), None))
        .unwrap_err();
    assert!(
        matches!(error, FormatError::StaleDocument { .. }),
        "{error:?}"
    );
    drop(session);
    std::fs::remove_dir_all(root).unwrap();
}

#[test]
fn rename_validates_the_new_name_before_touching_the_worker() {
    use mink_lsp::csharp::rename::RenameError;

    let (session, _recorder, root) = milestone14_session("rename-validate");
    let path = format!("{}/A.cs", root.display());

    // An invalid name is rejected before any snapshot or request.
    let error = block_on(session.rename(path.clone(), 0, 0, "1abc".into())).unwrap_err();
    assert!(matches!(error, RenameError::InvalidIdentifier { .. }), "{error:?}");
    let error = block_on(session.rename(path.clone(), 0, 0, "class".into())).unwrap_err();
    assert!(matches!(error, RenameError::ReservedKeyword { .. }), "{error:?}");

    // A valid name on an unsynced document is a validation error naming the
    // document instead of a worker failure.
    session
        .sync_document("/unrelated/A.cs".into(), "class A {}".into(), 1)
        .unwrap();
    let error = block_on(session.rename(path.clone(), 0, 0, "Renamed".into())).unwrap_err();
    assert!(
        matches!(error, RenameError::Validation(mink_lsp::csharp::edits::ProposalError::DocumentNotSynced { .. })),
        "{error:?}"
    );

    drop(session);
    std::fs::remove_dir_all(root).unwrap();
}

#[test]
fn prepare_rename_and_code_actions_require_a_synced_document() {
    use mink_lsp::csharp::code_actions::CodeActionError;
    use mink_lsp::csharp::edits::ProposalError;
    use mink_lsp::csharp::rename::RenameError;

    let (session, _recorder, root) = milestone14_session("prepare-missing");
    let path = format!("{}/A.cs", root.display());

    let error = block_on(session.prepare_rename(path.clone(), 0, 0)).unwrap_err();
    assert!(
        matches!(error, RenameError::Validation(ProposalError::DocumentNotSynced { .. })),
        "{error:?}"
    );

    let error = block_on(session.code_actions(path.clone(), 0, 0, &[])).unwrap_err();
    assert!(
        matches!(error, LspError::InvalidDocument { .. }),
        "{error:?}"
    );

    let error = block_on(session.resolve_code_action(path.clone(), "{".into())).unwrap_err();
    assert!(
        matches!(
            error,
            CodeActionError::Validation(ProposalError::DocumentNotSynced { .. })
        ),
        "{error:?}"
    );

    drop(session);
    std::fs::remove_dir_all(root).unwrap();
}

#[test]
fn code_actions_and_resolve_report_the_failed_worker_and_malformed_payloads() {
    use mink_lsp::csharp::code_actions::CodeActionError;

    let (session, _recorder, root) = milestone14_session("actions-failed");
    let path = format!("{}/A.cs", root.display());
    session
        .sync_document(path.clone(), "class A {}".into(), 1)
        .unwrap();

    // The synced buffer reaches the failed worker and gets its unavailable
    // error (not InvalidDocument), like completion and hover.
    let error = block_on(session.code_actions(path.clone(), 0, 0, &[])).unwrap_err();
    assert!(matches!(error, LspError::RequestFailed { .. }), "{error:?}");
    assert!(error.to_string().contains("unavailable"), "{error}");

    // A malformed resolve payload is rejected before any request.
    let error = block_on(session.resolve_code_action(path.clone(), "not json".into()))
        .unwrap_err();
    assert!(matches!(error, CodeActionError::Malformed { .. }), "{error:?}");

    drop(session);
    std::fs::remove_dir_all(root).unwrap();
}

#[test]
fn inline_fix_reviews_unsaved_and_unopened_files_and_rechecks_disk() {
    use mink_lsp::csharp::requests::file_uri;
    use serde_json::json;

    let (session, _recorder, root) = milestone14_session("inline-fix");
    let a = root.join("A.cs");
    let b = root.join("B.cs");
    let path = a.to_string_lossy().into_owned();
    session.sync_document(path.clone(), "unsaved".into(), 2).unwrap();
    std::fs::write(&b, "disk").unwrap();
    let edit = json!({
        "range": {"start":{"line":0,"character":0},"end":{"line":0,"character":0}},
        "newText": "// "
    });
    let action = json!({"title":"Comment","edit":{"changes":{
        (file_uri(&a)): [edit], (file_uri(&b)): [edit]
    }}});
    let proposal = block_on(session.resolve_code_action(path.clone(), action.to_string())).unwrap();
    assert_eq!(proposal.document(&file_uri(&a)).unwrap().after, "// unsaved");
    assert_eq!(proposal.document(&file_uri(&b)).unwrap().after, "// disk");
    assert_eq!(std::fs::read_to_string(&b).unwrap(), "disk");
    session.revalidate_proposal(&proposal).unwrap();
    std::fs::write(&b, "changed").unwrap();
    assert!(session.revalidate_proposal(&proposal).is_err());
    std::fs::write(&b, "disk").unwrap();
    session.sync_document(path.clone(), "changed".into(), 3).unwrap();
    assert!(session.revalidate_proposal(&proposal).is_err());

    let outside = root.with_extension("cs");
    std::fs::write(&outside, "outside").unwrap();
    let unsafe_action = json!({"edit":{"changes":{(file_uri(&outside)): [edit]}}});
    assert!(block_on(session.resolve_code_action(path, unsafe_action.to_string())).is_err());
    std::fs::remove_file(outside).unwrap();
    drop(session);
    std::fs::remove_dir_all(root).unwrap();
}

#[test]
fn synchronous_review_wrappers_map_errors_and_validate_against_the_session() {
    use mink_lsp::csharp::requests::file_uri;
    use mink_lsp::csharp::service::ReviewChange;

    let (session, _recorder, root) = milestone14_session("ffi-review");
    let document = root.join("A.cs");
    let path = document.to_string_lossy().into_owned();

    // Unsynced quick actions, action previews and rename placeholders map to
    // the typed `LspError` error surface.
    assert!(matches!(
        session.quick_actions(path.clone(), 0, 0, vec![]).unwrap_err(),
        LspError::InvalidDocument { .. }
    ));
    assert!(matches!(
        session.review_action(path.clone(), "{".into()).unwrap_err(),
        LspError::RequestFailed { .. }
    ));
    assert!(matches!(
        session.rename_placeholder(path.clone(), 0, 0).unwrap_err(),
        LspError::RequestFailed { .. }
    ));
    assert!(matches!(
        session
            .review_rename(path.clone(), 0, 0, "1abc".into())
            .unwrap_err(),
        LspError::RequestFailed { .. }
    ));

    let text = "class A {\n    int X;\n}\n";
    session.sync_document(path.clone(), text.into(), 2).unwrap();

    // A sync wrapper reaches the failed worker through the synced buffer.
    assert!(matches!(
        session.quick_actions(path.clone(), 0, 0, vec![]).unwrap_err(),
        LspError::RequestFailed { .. }
    ));

    // Every review change is revalidated against synced revisions.
    let change = ReviewChange {
        uri: file_uri(&document),
        version: 2,
        before: text.into(),
        after: "class A { int X; }\n".into(),
    };
    session.validate_review(vec![change.clone()]).unwrap();
    let stale_version = ReviewChange {
        version: 1,
        ..change.clone()
    };
    assert!(matches!(
        session.validate_review(vec![stale_version]).unwrap_err(),
        LspError::RequestFailed { .. }
    ));
    let stale_text = ReviewChange {
        before: "class A {}".into(),
        ..change.clone()
    };
    assert!(matches!(
        session.validate_review(vec![stale_text]).unwrap_err(),
        LspError::RequestFailed { .. }
    ));
    let missing = ReviewChange {
        uri: file_uri(&root.join("Missing.cs")),
        ..change.clone()
    };
    assert!(matches!(
        session.validate_review(vec![missing]).unwrap_err(),
        LspError::InvalidDocument { .. }
    ));

    session
        .sync_document(path.clone(), "class A { int Y; }\n".into(), 3)
        .unwrap();
    assert!(session.validate_review(vec![change]).is_err());

    drop(session);
    std::fs::remove_dir_all(root).unwrap();
}

#[test]
fn review_format_returns_no_changes_for_a_formatted_buffer_and_errors_when_unsynced() {
    let (session, _recorder, root) = milestone14_session("ffi-format");
    let document = root.join("A.cs");
    let path = document.to_string_lossy().into_owned();
    std::fs::write(&document, "SHOULD NOT CHANGE\n").unwrap();

    let formatted = "class A\n{\n    int X;\n}\n";
    session
        .sync_document(path.clone(), formatted.into(), 1)
        .unwrap();

    let formatter_available = match session.review_format(path.clone()) {
        Ok(changes) => {
            assert!(changes.is_empty(), "{changes:?}");
            true
        }
        // The host has no CSharpier; the formatting contract cannot be exercised.
        Err(LspError::Unavailable { message } | LspError::RequestFailed { message })
            if message.contains("CSharpier is not installed") =>
        {
            eprintln!("skipping formatting assertions: {message}");
            false
        }
        Err(other) => panic!("unexpected formatting error: {other:?}"),
    };

    if formatter_available {
        let unformatted = "class A {\n\tint X;\n}\n";
        session
            .sync_document(path.clone(), unformatted.into(), 2)
            .unwrap();
        let changes = session.review_format(path.clone()).unwrap();
        assert_eq!(changes.len(), 1, "{changes:?}");
        assert_eq!(changes[0].version, 2);
        assert_eq!(changes[0].before, unformatted);
        assert_ne!(changes[0].after, unformatted);
        assert!(changes[0].after.contains("int X;"), "{changes:?}");
    }

    let missing = session
        .review_format(format!("{}/Missing.cs", root.display()))
        .unwrap_err();
    assert!(matches!(missing, LspError::RequestFailed { .. }), "{missing:?}");

    assert_eq!(
        std::fs::read_to_string(&document).unwrap(),
        "SHOULD NOT CHANGE\n"
    );
    drop(session);
    std::fs::remove_dir_all(root).unwrap();
}
