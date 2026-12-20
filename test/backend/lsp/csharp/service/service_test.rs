use mink_lsp::csharp::completion::CompletionReason;
use mink_lsp::csharp::listener::{LanguageDiagnostic, LanguageListener};
use mink_lsp::csharp::service::{CSharpSession, LspError, accepted_sync_version};
use std::future::Future;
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
