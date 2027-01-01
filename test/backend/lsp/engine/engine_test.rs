use std::future::Future;
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicUsize, Ordering};
use std::sync::{Arc, Condvar, Mutex};
use std::task::{Context, Poll, Waker};
use std::time::{Duration, Instant};

use mink_lsp::csharp::completion::{CompletionItem, CompletionReason, CompletionResult};
use mink_lsp::csharp::listener::{LanguageDiagnostic, LanguageListener};
use mink_lsp::csharp::navigation::{
    NavigationResult, NavigationStatus, PeekResult, ReferenceSearchPage, ReferenceSearchStatus,
    ReferenceSearchValidation,
};
use mink_lsp::csharp::requests::{Position, Range};
use mink_lsp::csharp::service::{HoverResult, LspError, QuickAction, ReviewChange};
use mink_lsp::csharp::signature::SignatureHelp;
use mink_lsp::engine::{
    LanguageBackend, LanguageServerSession, ResolveEnv, StdioLaunch, StdioLspBackend, ToolResolver,
};

static NEXT_ID: AtomicUsize = AtomicUsize::new(0);

struct TempDir {
    path: PathBuf,
}

impl TempDir {
    fn new(label: &str) -> Self {
        let id = NEXT_ID.fetch_add(1, Ordering::Relaxed);
        let path = std::env::temp_dir().join(format!(
            "mink-engine-{label}-{}-{id}",
            std::process::id()
        ));
        let _ = std::fs::remove_dir_all(&path);
        std::fs::create_dir_all(&path).expect("create temp dir");
        Self { path }
    }
}

impl Drop for TempDir {
    fn drop(&mut self) {
        let _ = std::fs::remove_dir_all(&self.path);
    }
}

fn fixture() -> PathBuf {
    Path::new(env!("CARGO_MANIFEST_DIR"))
        .join("../../../test/backend/lsp/engine/fixtures/fake_engine_lsp.py")
}

fn chmod_executable(path: &Path) {
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        let mut permissions = std::fs::metadata(path).expect("metadata").permissions();
        permissions.set_mode(0o755);
        std::fs::set_permissions(path, permissions).expect("chmod");
    }
}

/// Installs the fake server as an executable tool in a tools directory: both
/// `<tools_dir>/<tool>/<bin>` and `<tools_dir>/<bin>` layouts are supported.
fn install_tool(tools_dir: &Path, tool_name: &str, bin: &str) -> PathBuf {
    let target = tools_dir.join(tool_name).join(bin);
    std::fs::create_dir_all(target.parent().expect("parent")).expect("create tool dir");
    std::fs::copy(fixture(), &target).expect("copy fixture");
    chmod_executable(&target);
    target
}

fn write_file(path: &Path, contents: &str) {
    if let Some(parent) = path.parent() {
        std::fs::create_dir_all(parent).expect("create parent");
    }
    std::fs::write(path, contents).expect("write file");
}

fn launch_fixture(workspace: &Path, mode: &str, log: &Path) -> StdioLaunch {
    let script = workspace.join(format!("fake-server-{mode}.py"));
    std::fs::copy(fixture(), &script).expect("copy fixture");
    chmod_executable(&script);
    StdioLaunch {
        program: script,
        args: vec![format!("--mode={mode}"), format!("--log={}", log.display())],
    }
}

fn open_launch(
    workspace: &Path,
    mode: &str,
    log: &Path,
    timeout: Duration,
    listener: Arc<dyn LanguageListener>,
) -> Arc<StdioLspBackend> {
    let launch = launch_fixture(workspace, mode, log);
    StdioLspBackend::open_with_launch("transport-fixture", workspace, launch, timeout, listener)
        .expect("open stdio backend")
}

fn log_text(path: &Path) -> String {
    std::fs::read_to_string(path).unwrap_or_default()
}

fn wait_for_log(path: &Path, needle: &str, timeout: Duration) -> String {
    let deadline = Instant::now() + timeout;
    loop {
        let text = log_text(path);
        if text.contains(needle) {
            return text;
        }
        if Instant::now() >= deadline {
            panic!("timed out waiting for log {needle:?}; log: {text}");
        }
        std::thread::sleep(Duration::from_millis(10));
    }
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

    fn statuses(&self) -> Vec<Status> {
        self.statuses.lock().unwrap().clone()
    }

    fn wait_for_state(&self, wanted: &str) -> Vec<Status> {
        self.wait_until_statuses(|statuses| statuses.iter().any(|status| status.state == wanted))
    }

    fn wait_until_statuses(&self, predicate: impl Fn(&[Status]) -> bool) -> Vec<Status> {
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

    fn wait_for_diagnostics(
        &self,
        predicate: impl Fn(&[(String, i64, Vec<LanguageDiagnostic>)]) -> bool,
    ) -> Vec<(String, i64, Vec<LanguageDiagnostic>)> {
        let guard = self.diagnostics.lock().unwrap();
        let (guard, _) = self
            .changed
            .wait_timeout_while(guard, Duration::from_secs(10), |diagnostics| {
                !predicate(diagnostics)
            })
            .unwrap();
        assert!(
            predicate(&guard),
            "timed out waiting for diagnostics; saw {guard:?}"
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

// ---------------------------------------------------------------------------
// ToolResolve: bundled-first lookup order without executing anything
// ---------------------------------------------------------------------------

#[test]
fn tool_resolver_prefers_bundled_then_home_then_path() {
    let tree = TempDir::new("resolver");
    let tools_dir = tree.path.join("bundle");
    let home = tree.path.join("home");
    let path_dir = tree.path.join("bin");

    let nested = tools_dir.join("tool").join("binary");
    let direct = tools_dir.join("binary");
    let home_bin = home.join(".mink/tools/tool/binary");
    let path_bin = path_dir.join("binary");

    let env = ResolveEnv {
        path_dirs: vec![path_dir.clone()],
        home: Some(home.clone()),
        exe_suffix: String::new(),
    };
    let resolver = ToolResolver::with_env(env);

    // Nothing installed: unavailable, and no process is spawned.
    assert_eq!(resolver.resolve("tool", "binary", Some(&tools_dir)), None);
    assert!(!resolver.available("tool", "binary", Some(&tools_dir)));

    write_file(&path_bin, "#!/bin/sh\n");
    assert_eq!(
        resolver.resolve("tool", "binary", Some(&tools_dir)),
        Some(path_bin.clone())
    );

    write_file(&home_bin, "#!/bin/sh\n");
    assert_eq!(
        resolver.resolve("tool", "binary", Some(&tools_dir)),
        Some(home_bin.clone())
    );

    write_file(&direct, "#!/bin/sh\n");
    assert_eq!(
        resolver.resolve("tool", "binary", Some(&tools_dir)),
        Some(direct.clone())
    );

    write_file(&nested, "#!/bin/sh\n");
    let resolved = resolver
        .resolve("tool", "binary", Some(&tools_dir))
        .expect("nested bundled tool");
    assert_eq!(resolved, nested);
    assert!(resolver.available("tool", "binary", Some(&tools_dir)));

    // Without a bundled directory the home tool wins over PATH.
    assert_eq!(
        resolver.resolve("tool", "binary", None),
        Some(home_bin)
    );

    // Same-name tool/bin layout (<tools>/tsgo/tsgo) and direct (<tools>/tsgo).
    let tsgo = tools_dir.join("tsgo").join("tsgo");
    write_file(&tsgo, "#!/bin/sh\n");
    assert_eq!(
        resolver.resolve("tsgo", "tsgo", Some(&tools_dir)),
        Some(tsgo)
    );
    assert!(!resolver.available("missing", "missing", Some(&tools_dir)));

    let direct_only = tree.path.join("direct-only");
    let flat = direct_only.join("sqls");
    write_file(&flat, "#!/bin/sh\n");
    assert_eq!(
        resolver.resolve("sqls", "sqls", Some(&direct_only)),
        Some(flat)
    );
}

// ---------------------------------------------------------------------------
// open_stdio wiring: tsgo launch args, lifecycle and diagnostics
// ---------------------------------------------------------------------------

#[test]
fn explicit_launch_reports_lifecycle_and_forwards_diagnostics() {
    let workspace = TempDir::new("tsgo-ws");
    let tools = TempDir::new("tsgo-tools");
    install_tool(&tools.path, "tsgo", "tsgo");
    let recorder = Recorder::new();

    // Transport fixture scripts are deliberately outside the native approval policy.
    let backend = StdioLspBackend::open_with_launch(
        "transport-fixture",
        &workspace.path,
        StdioLaunch {
            program: tools.path.join("tsgo/tsgo"),
            args: vec!["--lsp".to_owned(), "--stdio".to_owned()],
        },
        Duration::from_secs(5),
        recorder.clone(),
    )
    .expect("open transport fixture");
    let session = LanguageServerSession::from_backend(backend, workspace.path.clone());

    let statuses = recorder.wait_for_state("ready");
    let loading = statuses
        .iter()
        .position(|status| status.state == "loading")
        .expect("loading status precedes ready");
    let ready = statuses
        .iter()
        .position(|status| status.state == "ready")
        .expect("ready status");
    assert!(loading < ready, "{statuses:?}");

    // The fixture records argv: tsgo must be launched with --lsp --stdio.
    let argv = std::fs::read_to_string(workspace.path.join("mink-fake-lsp-argv.txt"))
        .expect("fixture records argv");
    assert!(argv.contains("--lsp"), "{argv}");
    assert!(argv.contains("--stdio"), "{argv}");

    let path = workspace.path.join("app.ts");
    let path_string = path.to_string_lossy().into_owned();
    session
        .sync_document(path_string.clone(), "broken code\n".to_owned(), 1)
        .expect("sync broken");

    let seen = recorder.wait_for_diagnostics(|items| {
        items
            .iter()
            .any(|(item_path, version, diagnostics)| {
                item_path == &path_string && *version == 1 && diagnostics.len() == 1
            })
    });
    let (_, _, items) = seen
        .iter()
        .find(|(item_path, version, _)| item_path == &path_string && *version == 1)
        .expect("broken diagnostics");
    assert_eq!(items[0].code, "FAKE001");
    assert_eq!(items[0].severity, "error");
    assert_eq!(items[0].message, "TypeScript issue");
    assert_eq!(items[0].start_line, 0);
    assert_eq!(items[0].start_column, 0);
    assert_eq!(items[0].end_line, 0);
    assert_eq!(items[0].end_column, 5);

    session
        .sync_document(path_string.clone(), "clean code\n".to_owned(), 2)
        .expect("sync clean");
    recorder.wait_for_diagnostics(|items| {
        items.iter().any(|(item_path, version, diagnostics)| {
            item_path == &path_string && *version == 2 && diagnostics.is_empty()
        })
    });

    session.close_document(path_string.clone()).expect("close");
    recorder.wait_for_diagnostics(|items| {
        items
            .iter()
            .any(|(item_path, _, diagnostics)| item_path == &path_string && diagnostics.is_empty())
    });

    drop(session);
    let statuses = recorder.statuses();
    assert!(
        statuses.iter().any(|status| status.state == "closed"),
        "drop emits closed: {statuses:?}"
    );
    let log = std::fs::read_to_string(workspace.path.join("mink-fake-lsp-argv.txt")).unwrap();
    assert!(!log.is_empty());
}

#[test]
fn open_stdio_tsgo_sends_shutdown_and_exit_on_drop() {
    let workspace = TempDir::new("tsgo-drop");
    let tools = TempDir::new("tsgo-drop-tools");
    install_tool(&tools.path, "tsgo", "tsgo");
    // A log file cannot be passed through the production spec, so create a
    // wrapper script that records invocations and forwards to the fixture.
    let log = workspace.path.join("lsp.log");
    let wrapper = tools.path.join("tsgo").join("tsgo");
    let script = format!(
        "#!/bin/sh\nexec python3 '{}' --log='{}' \"$@\"\n",
        fixture().display(),
        log.display()
    );
    write_file(&wrapper, &script);
    chmod_executable(&wrapper);
    let recorder = Recorder::new();

    // Transport fixture scripts are deliberately outside the native approval policy.
    let backend = StdioLspBackend::open_with_launch(
        "transport-fixture",
        &workspace.path,
        StdioLaunch {
            program: tools.path.join("tsgo/tsgo"),
            args: vec!["--lsp".to_owned(), "--stdio".to_owned()],
        },
        Duration::from_secs(5),
        recorder.clone(),
    )
    .expect("open transport fixture");
    let session = LanguageServerSession::from_backend(backend, workspace.path.clone());
    recorder.wait_for_state("ready");
    drop(session);

    let log = wait_for_log(&log, "\"exit\"", Duration::from_secs(5));
    assert!(log.contains("\"shutdown\""), "{log}");
    assert!(log.contains("\"exit\""), "{log}");
    assert!(
        recorder
            .statuses()
            .iter()
            .any(|status| status.state == "closed"),
        "closed status emitted"
    );
}

#[test]
fn stdio_handles_string_ids_pull_diagnostics_and_paramless_shutdown() {
    let workspace = TempDir::new("pull-tsgo");
    let log = workspace.path.join("lsp.log");
    let recorder = Recorder::new();
    let backend = open_launch(
        &workspace.path,
        "pull-tsgo",
        &log,
        Duration::from_secs(5),
        recorder.clone(),
    );
    let session = LanguageServerSession::from_backend(
        backend as Arc<dyn LanguageBackend>,
        workspace.path.clone(),
    );

    recorder.wait_for_state("ready");
    let log_after_init = wait_for_log(&log, "\"ts1\"", Duration::from_secs(5));
    assert!(
        log_after_init.contains("\"method\":\"client-response\"")
            && log_after_init.contains("\"id\":\"ts1\"")
            && log_after_init.contains("\"result\":null"),
        "expected null response to string-ID server request: {log_after_init}"
    );

    let path = workspace.path.join("app.ts");
    let path_string = path.to_string_lossy().into_owned();
    session
        .sync_document(path_string.clone(), "const broken = 'x';\n".to_owned(), 1)
        .expect("sync broken");
    let seen = recorder.wait_for_diagnostics(|items| {
        items.iter().any(|(item_path, version, diagnostics)| {
            item_path == &path_string && *version == 1 && diagnostics.len() == 1
        })
    });
    let (_, _, items) = seen
        .iter()
        .find(|(item_path, version, _)| item_path == &path_string && *version == 1)
        .expect("pulled diagnostics");
    assert_eq!(items[0].code, "2322");
    assert_eq!(items[0].severity, "error");
    assert_eq!(items[0].start_line, 0);
    assert_eq!(items[0].start_column, 6);
    assert_eq!(items[0].end_column, 7);

    session
        .sync_document(path_string.clone(), "const ok = 1;\n".to_owned(), 2)
        .expect("sync clean");
    recorder.wait_for_diagnostics(|items| {
        items.iter().any(|(item_path, version, diagnostics)| {
            item_path == &path_string && *version == 2 && diagnostics.is_empty()
        })
    });

    drop(session);
    let final_log = wait_for_log(&log, "\"exit\"", Duration::from_secs(5));
    assert!(
        !final_log.contains("shutdown-had-params"),
        "shutdown must omit params: {final_log}"
    );
    assert!(final_log.contains("\"shutdown\""), "{final_log}");
    assert!(final_log.contains("\"exit\""), "{final_log}");
}

// ---------------------------------------------------------------------------
// Sync, completion, signature help, hover
// ---------------------------------------------------------------------------

#[test]
fn incremental_sync_and_hover_round_trip() {
    let workspace = TempDir::new("sync");
    let log = workspace.path.join("lsp.log");
    let recorder = Recorder::new();
    let backend = open_launch(
        &workspace.path,
        "full",
        &log,
        Duration::from_secs(5),
        recorder.clone(),
    );
    let session = LanguageServerSession::from_backend(
        backend as Arc<dyn LanguageBackend>,
        workspace.path.clone(),
    );

    let path = workspace.path.join("app.ts");
    let path_string = path.to_string_lossy().into_owned();
    session
        .sync_document(path_string.clone(), "const value = 1;\n".to_owned(), 1)
        .unwrap();
    session
        .sync_document(path_string.clone(), "const other = 2;\n".to_owned(), 2)
        .unwrap();

    let hover = block_on(session.hover(path_string.clone(), 0, 6)).expect("hover");
    assert!(
        hover.contents.contains("const other = 2;"),
        "server applied incremental sync: {:?}",
        hover.contents
    );
    assert!(hover.contents.contains("Hover 0:6:"), "{:?}", hover.contents);
    assert!(hover.range.is_some());

    let log = wait_for_log(&log, "textDocument/didChange", Duration::from_secs(3));
    assert!(log.contains("textDocument/didOpen"), "{log}");
    drop(session);
}

#[test]
fn completion_resolve_signature_help_and_hover() {
    let workspace = TempDir::new("completion");
    let log = workspace.path.join("lsp.log");
    let recorder = Recorder::new();
    let backend = open_launch(
        &workspace.path,
        "full",
        &log,
        Duration::from_secs(5),
        recorder.clone(),
    );
    let session = LanguageServerSession::from_backend(
        backend as Arc<dyn LanguageBackend>,
        workspace.path.clone(),
    );
    let path = workspace.path.join("app.ts");
    let path_string = path.to_string_lossy().into_owned();
    session
        .sync_document(path_string.clone(), "fa\nfn call(a, b)\n".to_owned(), 1)
        .unwrap();

    let result: CompletionResult =
        block_on(session.completion(path_string.clone(), 0, 2, CompletionReason::Explicit))
            .expect("completion");
    assert!(!result.is_incomplete);
    assert_eq!(result.items.len(), 2);
    let fake = result
        .items
        .iter()
        .find(|item| item.label == "fakeSymbol")
        .expect("fakeSymbol item");
    assert_eq!(fake.insert_text, "fakeSymbol");
    assert_eq!(fake.replacement_range.start, Position::new(0, 0));
    assert_eq!(fake.replacement_range.end, Position::new(0, 2));
    assert!(fake.resolve_data.is_some(), "unresolved item keeps data");
    let inline = result
        .items
        .iter()
        .find(|item| item.label == "inlineSymbol")
        .expect("inlineSymbol item");
    assert_eq!(
        inline.documentation.as_deref(),
        Some("Inline docs")
    );
    assert!(inline.resolve_data.is_none());

    let resolved = block_on(session.resolve_completion(
        path_string.clone(),
        fake.resolve_data.clone().expect("resolve data"),
    ))
    .expect("resolve completion");
    assert_eq!(resolved.label, "fakeSymbol");
    assert_eq!(resolved.detail.as_deref(), Some("resolved detail"));
    assert_eq!(
        resolved.documentation.as_deref(),
        Some("Resolved documentation")
    );
    assert!(resolved.resolve_data.is_none());

    let signature: Option<SignatureHelp> =
        block_on(session.signature_help(path_string.clone(), 1, 12)).expect("signature help");
    let signature = signature.expect("signature help present");
    assert_eq!(signature.selected, 0);
    assert_eq!(signature.signatures.len(), 1);
    assert_eq!(signature.signatures[0].before, "fn(a, ");
    assert_eq!(signature.signatures[0].parameter, "b");
    assert_eq!(signature.signatures[0].after, ")");

    let hover: HoverResult =
        block_on(session.hover(path_string.clone(), 1, 3)).expect("hover");
    assert!(hover.contents.contains("fn call(a, b)"), "{:?}", hover.contents);
    assert_eq!(hover.range, Some(Range::new(Position::new(1, 3), Position::new(1, 6))));

    drop(session);
}

// ---------------------------------------------------------------------------
// Navigation, peek and reference paging
// ---------------------------------------------------------------------------

#[test]
fn navigation_definition_implementation_type_definition_and_peek() {
    let workspace = TempDir::new("navigation");
    let log = workspace.path.join("lsp.log");
    write_file(
        &workspace.path.join("other.ts"),
        "zero\none\nfunction foo() {}\nimpl foo\n",
    );
    let recorder = Recorder::new();
    let backend = open_launch(
        &workspace.path,
        "full",
        &log,
        Duration::from_secs(5),
        recorder.clone(),
    );
    let session = LanguageServerSession::from_backend(
        backend as Arc<dyn LanguageBackend>,
        workspace.path.clone(),
    );
    let path = workspace.path.join("app.ts");
    let path_string = path.to_string_lossy().into_owned();
    session
        .sync_document(path_string.clone(), "const foo = 1;\n".to_owned(), 1)
        .unwrap();

    let definition: NavigationResult =
        block_on(session.find_definition(path_string.clone(), 0, 6)).expect("definition");
    assert_eq!(definition.status, NavigationStatus::Found);
    assert_eq!(definition.origin.name, "foo");
    assert_eq!(definition.origin.document_version, 1);
    assert_eq!(definition.targets.len(), 1);
    let target = &definition.targets[0];
    assert!(target.path.ends_with("other.ts"), "{}", target.path);
    assert_eq!(target.selection_range.start, Position::new(2, 9));
    assert_eq!(target.selection_range.end, Position::new(2, 12));
    assert!(target.preview.contains("function foo() {}"), "{}", target.preview);

    let peek: PeekResult =
        block_on(session.peek_definition(path_string.clone(), 0, 6, 1)).expect("peek");
    assert_eq!(peek.navigation.status, NavigationStatus::Found);
    assert_eq!(peek.previews.len(), 1);
    assert!(peek.previews[0].lines.iter().any(|line| line.contains("function foo()")));
    assert!(peek.previews[0].is_synced == false);

    let implementation: NavigationResult =
        block_on(session.find_implementations(path_string.clone(), 0, 6))
            .expect("implementation");
    assert_eq!(implementation.status, NavigationStatus::Found);
    assert_eq!(implementation.targets.len(), 1);

    let type_definition: NavigationResult =
        block_on(session.find_type_definition(path_string.clone(), 0, 6))
            .expect("type definition");
    assert_eq!(type_definition.status, NavigationStatus::Found);
    assert_eq!(type_definition.targets.len(), 1);

    session
        .sync_document(path_string.clone(), "nodef\n".to_owned(), 2)
        .unwrap();
    let missing: NavigationResult =
        block_on(session.find_definition(path_string.clone(), 0, 0)).expect("missing definition");
    assert_eq!(missing.status, NavigationStatus::NotFound);
    assert!(missing.targets.is_empty());
    assert!(missing.message.contains("No definition"));

    drop(session);
}

#[test]
fn reference_search_pages_dedupes_and_cancels() {
    let workspace = TempDir::new("references");
    let log = workspace.path.join("lsp.log");
    write_file(&workspace.path.join("other.ts"), "foo\nbar\nfoo\nbaz\n");
    let recorder = Recorder::new();
    let backend = open_launch(
        &workspace.path,
        "full",
        &log,
        Duration::from_secs(5),
        recorder.clone(),
    );
    let session = LanguageServerSession::from_backend(
        backend as Arc<dyn LanguageBackend>,
        workspace.path.clone(),
    );
    let path = workspace.path.join("app.ts");
    let path_string = path.to_string_lossy().into_owned();
    session
        .sync_document(path_string.clone(), "foo bar\nfoo baz\n".to_owned(), 1)
        .unwrap();

    let first: ReferenceSearchPage =
        block_on(session.start_reference_search(path_string.clone(), 0, 1, true, 2))
            .expect("start references");
    assert_eq!(first.status, ReferenceSearchStatus::Found);
    assert_eq!(first.query.symbol, "foo");
    assert_eq!(first.total_rows, 5, "duplicate range is deduplicated");
    assert_eq!(first.rows_on_page, 2);
    assert!(first.has_more);
    assert_eq!(first.next_offset, Some(2));
    assert!(!first.groups.is_empty());
    let search_id = first.search_id.clone();

    let second = session
        .reference_search_page(search_id.clone(), 2, 2)
        .expect("page 2");
    assert_eq!(second.rows_on_page, 2);
    assert!(second.has_more);
    assert_eq!(second.next_offset, Some(4));

    let third = session
        .reference_search_page(search_id.clone(), 4, 2)
        .expect("page 3");
    assert_eq!(third.rows_on_page, 1);
    assert!(!third.has_more);
    assert_eq!(third.next_offset, None);

    assert!(session.cancel_reference_search(search_id.clone()));
    let cancelled = session
        .reference_search_page(search_id.clone(), 0, 2)
        .expect("cancelled page");
    assert_eq!(cancelled.status, ReferenceSearchStatus::Cancelled);
    assert!(cancelled.groups.is_empty());

    let inactive = session
        .reference_search_page("refs-unknown".to_owned(), 0, 2)
        .expect("inactive page");
    assert_eq!(inactive.status, ReferenceSearchStatus::Cancelled);

    drop(session);
}

// ---------------------------------------------------------------------------
// Code actions, rename, formatting
// ---------------------------------------------------------------------------

#[test]
fn quick_actions_and_review_action_are_version_validated() {
    let workspace = TempDir::new("actions");
    let log = workspace.path.join("lsp.log");
    let recorder = Recorder::new();
    let backend = open_launch(
        &workspace.path,
        "full",
        &log,
        Duration::from_secs(5),
        recorder.clone(),
    );
    let session = LanguageServerSession::from_backend(
        backend as Arc<dyn LanguageBackend>,
        workspace.path.clone(),
    );
    let path = workspace.path.join("app.ts");
    let path_string = path.to_string_lossy().into_owned();
    session
        .sync_document(path_string.clone(), "broken code\n".to_owned(), 1)
        .unwrap();

    let diagnostics = vec![LanguageDiagnostic {
        code: "FAKE001".to_owned(),
        message: "issue".to_owned(),
        severity: "error".to_owned(),
        start_line: 0,
        start_column: 0,
        end_line: 0,
        end_column: 10,
    }];
    let actions: Vec<QuickAction> = session
        .quick_actions(path_string.clone(), 0, 2, diagnostics)
        .expect("quick actions");
    assert_eq!(actions.len(), 1, "{actions:?}");
    assert_eq!(actions[0].title, "Fix fake issue");
    assert_eq!(actions[0].description, "quickfix");
    assert!(!actions[0].payload.is_empty());

    let changes: Vec<ReviewChange> = session
        .review_action(path_string.clone(), actions[0].payload.clone())
        .expect("review action");
    assert_eq!(changes.len(), 1);
    assert_eq!(changes[0].version, 1);
    assert_eq!(changes[0].before, "broken code\n");
    assert_eq!(changes[0].after, "fixed code\n");
    assert!(changes[0].uri.ends_with("app.ts"), "{}", changes[0].uri);

    session.validate_review(changes).expect("validate current");
    drop(session);
}

#[test]
fn rename_placeholder_and_multidocument_review_rename() {
    let workspace = TempDir::new("rename");
    let log = workspace.path.join("lsp.log");
    write_file(&workspace.path.join("other.ts"), "xxx\nfoo\n");
    let recorder = Recorder::new();
    let backend = open_launch(
        &workspace.path,
        "full",
        &log,
        Duration::from_secs(5),
        recorder.clone(),
    );
    let session = LanguageServerSession::from_backend(
        backend as Arc<dyn LanguageBackend>,
        workspace.path.clone(),
    );
    let path = workspace.path.join("app.ts");
    let path_string = path.to_string_lossy().into_owned();
    session
        .sync_document(path_string.clone(), "broken foo\n".to_owned(), 1)
        .unwrap();

    // The server returns only a range; the engine derives the placeholder text.
    let placeholder = session
        .rename_placeholder(path_string.clone(), 0, 0)
        .expect("placeholder");
    assert_eq!(placeholder, "broken");

    let changes = session
        .review_rename(path_string.clone(), 0, 0, "renamed".to_owned())
        .expect("review rename");
    assert_eq!(changes.len(), 2, "{changes:?}");
    let own = changes
        .iter()
        .find(|change| change.uri.ends_with("app.ts"))
        .expect("own document");
    assert_eq!(own.version, 1);
    assert_eq!(own.before, "broken foo\n");
    assert_eq!(own.after, "renamed foo\n");
    let disk = changes
        .iter()
        .find(|change| change.uri.ends_with("other.ts"))
        .expect("disk document");
    assert_eq!(disk.version, 0);
    assert_eq!(disk.before, "xxx\nfoo\n");
    assert_eq!(disk.after, "xxx\nrenamed\n");

    // Unresolved prepareRename returns a typed error, not a panic.
    session
        .sync_document(path_string.clone(), "norename\n".to_owned(), 2)
        .unwrap();
    assert!(session.rename_placeholder(path_string.clone(), 0, 0).is_err());

    drop(session);
}

#[test]
fn formatting_and_selection_formatting_build_review_changes() {
    let workspace = TempDir::new("format");
    let log = workspace.path.join("lsp.log");
    let recorder = Recorder::new();
    let backend = open_launch(
        &workspace.path,
        "full",
        &log,
        Duration::from_secs(5),
        recorder.clone(),
    );
    let session = LanguageServerSession::from_backend(
        backend as Arc<dyn LanguageBackend>,
        workspace.path.clone(),
    );
    let path = workspace.path.join("app.ts");
    let path_string = path.to_string_lossy().into_owned();
    session
        .sync_document(path_string.clone(), "let x=1;\n".to_owned(), 1)
        .unwrap();

    let changes = session.review_format(path_string.clone()).expect("format");
    assert_eq!(changes.len(), 1);
    assert_eq!(changes[0].version, 1);
    assert_eq!(changes[0].before, "let x=1;\n");
    assert_eq!(changes[0].after, "// formatted\nlet x=1;\n");

    session
        .sync_document(path_string.clone(), "line0\nline1\n".to_owned(), 2)
        .unwrap();
    let inverted = session
        .review_format_selection(
            path_string.clone(),
            Range::new(Position::new(1, 5), Position::new(1, 2)),
        )
        .expect("inverted selection");
    assert!(inverted.is_empty());

    let selection = session
        .review_format_selection(
            path_string.clone(),
            Range::new(Position::new(1, 0), Position::new(1, 5)),
        )
        .expect("range format");
    assert_eq!(selection.len(), 1);
    assert_eq!(selection[0].before, "line0\nline1\n");
    assert_eq!(selection[0].after, "line0\nINLINE\n");

    drop(session);
}

// ---------------------------------------------------------------------------
// Capability negotiation: missing optional capabilities degrade gracefully
// ---------------------------------------------------------------------------

#[test]
fn unsupported_capabilities_degrade_without_sending_requests() {
    let workspace = TempDir::new("limited");
    let log = workspace.path.join("lsp.log");
    let recorder = Recorder::new();
    let backend = open_launch(
        &workspace.path,
        "limited",
        &log,
        Duration::from_secs(5),
        recorder.clone(),
    );
    let session = LanguageServerSession::from_backend(
        backend as Arc<dyn LanguageBackend>,
        workspace.path.clone(),
    );
    let path = workspace.path.join("app.ts");
    let path_string = path.to_string_lossy().into_owned();
    session
        .sync_document(path_string.clone(), "foo bar\n".to_owned(), 1)
        .unwrap();

    let implementation =
        block_on(session.find_implementations(path_string.clone(), 0, 1)).unwrap();
    assert_eq!(implementation.status, NavigationStatus::Unsupported);
    assert!(implementation.message.contains("not supported"));

    let type_definition =
        block_on(session.find_type_definition(path_string.clone(), 0, 1)).unwrap();
    assert_eq!(type_definition.status, NavigationStatus::Unsupported);

    let references =
        block_on(session.start_reference_search(path_string.clone(), 0, 1, true, 10)).unwrap();
    assert_eq!(references.status, ReferenceSearchStatus::Unsupported);
    assert!(references.message.contains("not supported"));
    assert!(references.groups.is_empty());

    let rename_error = session
        .rename_placeholder(path_string.clone(), 0, 0)
        .expect_err("rename unsupported");
    assert!(matches!(rename_error, LspError::RequestFailed { .. }));
    assert!(rename_error.to_string().contains("not supported"));
    assert!(
        session
            .review_rename(path_string.clone(), 0, 0, "other".to_owned())
            .is_err()
    );

    assert!(session.review_format(path_string.clone()).unwrap().is_empty());
    assert!(
        session
            .review_format_selection(
                path_string.clone(),
                Range::new(Position::new(0, 0), Position::new(0, 3)),
            )
            .unwrap()
            .is_empty()
    );

    let log = log_text(&log);
    for forbidden in [
        "textDocument/implementation",
        "textDocument/typeDefinition",
        "textDocument/references",
        "textDocument/rename",
        "textDocument/prepareRename",
        "textDocument/formatting",
        "textDocument/rangeFormatting",
    ] {
        assert!(
            !log.contains(forbidden),
            "unsupported request {forbidden} was sent; log: {log}"
        );
    }
    drop(session);
}

// ---------------------------------------------------------------------------
// Cancellation, superseding, timeouts, malformed frames and early exits
// ---------------------------------------------------------------------------

#[test]
fn request_timeout_cancels_on_the_wire() {
    let workspace = TempDir::new("timeout");
    let log = workspace.path.join("lsp.log");
    let recorder = Recorder::new();
    let backend = open_launch(
        &workspace.path,
        "full",
        &log,
        Duration::from_millis(250),
        recorder.clone(),
    );
    let session = LanguageServerSession::from_backend(
        backend as Arc<dyn LanguageBackend>,
        workspace.path.clone(),
    );
    let path = workspace.path.join("app.ts");
    let path_string = path.to_string_lossy().into_owned();
    session
        .sync_document(path_string.clone(), "norespond\n".to_owned(), 1)
        .unwrap();

    let error = block_on(session.hover(path_string.clone(), 0, 0)).expect_err("timeout");
    assert!(matches!(error, LspError::RequestFailed { .. }));
    assert!(
        error.to_string().to_ascii_lowercase().contains("timed out"),
        "{error}"
    );
    let log = wait_for_log(&log, "$/cancelRequest", Duration::from_secs(3));
    assert!(log.contains("$/cancelRequest"), "{log}");
    drop(session);
}

#[test]
fn newer_request_supersedes_previous_by_cancel_key() {
    let workspace = TempDir::new("supersede");
    let log = workspace.path.join("lsp.log");
    let recorder = Recorder::new();
    let backend = open_launch(
        &workspace.path,
        "full",
        &log,
        Duration::from_secs(3),
        recorder.clone(),
    );
    let session = LanguageServerSession::from_backend(
        backend as Arc<dyn LanguageBackend>,
        workspace.path.clone(),
    );
    let path = workspace.path.join("app.ts");
    let path_string = path.to_string_lossy().into_owned();
    session
        .sync_document(path_string.clone(), "slow request\n".to_owned(), 1)
        .unwrap();

    let first_session = Arc::clone(&session);
    let first_path = path_string.clone();
    let first = std::thread::spawn(move || block_on(first_session.hover(first_path, 0, 0)));

    // Wait until the server has received the slow hover before superseding it.
    wait_for_log(&log, "\"textDocument/hover\"", Duration::from_secs(3));
    session
        .sync_document(path_string.clone(), "fast request\n".to_owned(), 2)
        .unwrap();
    let second = block_on(session.hover(path_string.clone(), 0, 0)).expect("second hover");
    assert!(
        second.contents.contains("fast request"),
        "{:?}",
        second.contents
    );

    let first_result = first.join().expect("first hover thread");
    let first_error = first_result.expect_err("first hover is superseded");
    assert!(
        first_error.to_string().contains("superseded"),
        "{first_error}"
    );
    let log = wait_for_log(&log, "$/cancelRequest", Duration::from_secs(3));
    assert!(log.contains("$/cancelRequest"), "{log}");
    drop(session);
}

#[test]
fn early_exit_reports_failed_without_panicking() {
    let workspace = TempDir::new("early-exit");
    let log = workspace.path.join("lsp.log");
    let recorder = Recorder::new();
    let launch = launch_fixture(&workspace.path, "exit-early", &log);
    let result = StdioLspBackend::open_with_launch(
        "transport-fixture",
        &workspace.path,
        launch,
        Duration::from_secs(2),
        recorder.clone(),
    );
    let error = match result {
        Ok(_) => panic!("early exit must fail to initialize"),
        Err(error) => error,
    };
    assert!(matches!(error, LspError::Unavailable { .. }), "{error:?}");
    let statuses = recorder.wait_for_state("failed");
    assert!(
        statuses.iter().any(|status| status.state == "loading"),
        "{statuses:?}"
    );
}

#[test]
fn malformed_frame_marks_session_failed_and_later_requests_error() {
    let workspace = TempDir::new("malformed");
    let log = workspace.path.join("lsp.log");
    let recorder = Recorder::new();
    let backend = open_launch(
        &workspace.path,
        "malformed",
        &log,
        Duration::from_secs(2),
        recorder.clone(),
    );
    let session = LanguageServerSession::from_backend(
        backend as Arc<dyn LanguageBackend>,
        workspace.path.clone(),
    );
    let path = workspace.path.join("app.ts");
    let path_string = path.to_string_lossy().into_owned();
    session
        .sync_document(path_string.clone(), "foo\n".to_owned(), 1)
        .unwrap();

    // The hover request receives a malformed frame; the engine fails the
    // request and marks the session failed instead of crashing.
    let error = block_on(session.hover(path_string.clone(), 0, 0)).expect_err("malformed response");
    assert!(matches!(error, LspError::RequestFailed { .. }), "{error:?}");
    let statuses = recorder.wait_for_state("failed");
    assert!(
        statuses.iter().any(|status| status.state == "failed"),
        "{statuses:?}"
    );
    // A later request returns an error instead of crashing the engine.
    let error = block_on(session.hover(path_string.clone(), 0, 0)).expect_err("closed session");
    assert!(matches!(error, LspError::RequestFailed { .. }), "{error:?}");
    drop(session);
}

// ---------------------------------------------------------------------------
// Review validation and wrapping an in-process backend
// ---------------------------------------------------------------------------

#[test]
fn validate_review_rejects_stale_versions_and_contents() {
    let workspace = TempDir::new("validate");
    let log = workspace.path.join("lsp.log");
    let recorder = Recorder::new();
    let backend = open_launch(
        &workspace.path,
        "full",
        &log,
        Duration::from_secs(5),
        recorder.clone(),
    );
    let session = LanguageServerSession::from_backend(
        backend as Arc<dyn LanguageBackend>,
        workspace.path.clone(),
    );
    let path = workspace.path.join("app.ts");
    let path_string = path.to_string_lossy().into_owned();
    session
        .sync_document(path_string.clone(), "before\n".to_owned(), 1)
        .unwrap();
    let change = ReviewChange {
        uri: mink_lsp::csharp::requests::file_uri(&path),
        version: 1,
        before: "before\n".to_owned(),
        after: "after\n".to_owned(),
    };
    session.validate_review(vec![change.clone()]).expect("current review");

    session
        .sync_document(path_string.clone(), "before\n".to_owned(), 2)
        .unwrap();
    let stale = session.validate_review(vec![change.clone()]).expect_err("stale version");
    assert!(matches!(stale, LspError::RequestFailed { .. }));

    let wrong_content = ReviewChange {
        version: 2,
        before: "other\n".to_owned(),
        ..change
    };
    assert!(
        session
            .validate_review(vec![wrong_content])
            .expect_err("stale content")
            .to_string()
            .contains("content changed")
    );

    let unsynced = ReviewChange {
        uri: mink_lsp::csharp::requests::file_uri(&workspace.path.join("missing.ts")),
        version: 0,
        before: "x".to_owned(),
        after: "y".to_owned(),
    };
    let error = session.validate_review(vec![unsynced]).expect_err("unsynced");
    assert!(matches!(error, LspError::InvalidDocument { .. }), "{error:?}");

    drop(session);
}

/// Minimal in-process backend used to verify `from_backend` wrapping and the
/// session's accepted-sync-version semantics.
struct InProcessBackend {
    language: String,
    synced: Mutex<Vec<(PathBuf, String, i64)>>,
    closed: Mutex<Vec<PathBuf>>,
}

impl InProcessBackend {
    fn new(language: &str) -> Arc<Self> {
        Arc::new(Self {
            language: language.to_owned(),
            synced: Mutex::new(Vec::new()),
            closed: Mutex::new(Vec::new()),
        })
    }
}

impl LanguageBackend for InProcessBackend {
    fn language_id(&self) -> &str {
        &self.language
    }

    fn sync_document(&self, path: &Path, text: &str, version: i64) -> Result<(), LspError> {
        self.synced
            .lock()
            .unwrap()
            .push((path.to_path_buf(), text.to_owned(), version));
        Ok(())
    }

    fn close_document(&self, path: &Path) -> Result<(), LspError> {
        self.closed.lock().unwrap().push(path.to_path_buf());
        Ok(())
    }

    fn completion(
        &self,
        _path: &Path,
        _text: &str,
        _version: i64,
        _position: Position,
        _reason: CompletionReason,
    ) -> Result<CompletionResult, LspError> {
        Ok(CompletionResult {
            items: vec![],
            is_incomplete: false,
        })
    }

    fn resolve_completion(
        &self,
        _path: &Path,
        _text: &str,
        _version: i64,
        _data: &str,
    ) -> Result<CompletionItem, LspError> {
        Err(LspError::RequestFailed {
            message: "unsupported".to_owned(),
        })
    }

    fn signature_help(
        &self,
        _path: &Path,
        _text: &str,
        _version: i64,
        _position: Position,
    ) -> Result<Option<SignatureHelp>, LspError> {
        Ok(None)
    }

    fn hover(
        &self,
        _path: &Path,
        _text: &str,
        _version: i64,
        position: Position,
    ) -> Result<HoverResult, LspError> {
        Ok(HoverResult {
            contents: format!("in-process hover {}:{}", position.line, position.character),
            range: Some(Range::new(position, position)),
        })
    }

    fn find_definition(
        &self,
        _path: &Path,
        _text: &str,
        _version: i64,
        _position: Position,
    ) -> Result<NavigationResult, LspError> {
        Err(LspError::RequestFailed {
            message: "unsupported".to_owned(),
        })
    }

    fn find_implementations(
        &self,
        _path: &Path,
        _text: &str,
        _version: i64,
        _position: Position,
    ) -> Result<NavigationResult, LspError> {
        Err(LspError::RequestFailed {
            message: "unsupported".to_owned(),
        })
    }

    fn find_type_definition(
        &self,
        _path: &Path,
        _text: &str,
        _version: i64,
        _position: Position,
    ) -> Result<NavigationResult, LspError> {
        Err(LspError::RequestFailed {
            message: "unsupported".to_owned(),
        })
    }

    fn peek_definition(
        &self,
        _path: &Path,
        _text: &str,
        _version: i64,
        _position: Position,
        _context_lines: u32,
    ) -> Result<PeekResult, LspError> {
        Err(LspError::RequestFailed {
            message: "unsupported".to_owned(),
        })
    }

    fn start_reference_search(
        &self,
        _path: &Path,
        _text: &str,
        _version: i64,
        _position: Position,
        _include_declaration: bool,
        _page_size: u32,
    ) -> Result<ReferenceSearchPage, LspError> {
        Err(LspError::RequestFailed {
            message: "unsupported".to_owned(),
        })
    }

    fn next_reference_page(
        &self,
        _search_id: &str,
        _offset: u32,
        _page_size: u32,
    ) -> Result<ReferenceSearchPage, LspError> {
        Err(LspError::RequestFailed {
            message: "unsupported".to_owned(),
        })
    }

    fn cancel_reference_search(&self, _search_id: &str) -> bool {
        false
    }

    fn validate_reference_search(
        &self,
        _search_id: &str,
    ) -> Result<ReferenceSearchValidation, LspError> {
        Err(LspError::RequestFailed {
            message: "unsupported".to_owned(),
        })
    }

    fn quick_actions(
        &self,
        _path: &Path,
        _text: &str,
        _version: i64,
        _position: Position,
        _diagnostics: &[LanguageDiagnostic],
    ) -> Result<Vec<QuickAction>, LspError> {
        Ok(vec![])
    }

    fn review_action(&self, _path: &Path, _payload: &str) -> Result<Vec<ReviewChange>, LspError> {
        Ok(vec![])
    }

    fn rename_placeholder(
        &self,
        _path: &Path,
        _text: &str,
        _version: i64,
        _position: Position,
    ) -> Result<String, LspError> {
        Err(LspError::RequestFailed {
            message: "unsupported".to_owned(),
        })
    }

    fn review_rename(
        &self,
        _path: &Path,
        _text: &str,
        _version: i64,
        _position: Position,
        _new_name: &str,
    ) -> Result<Vec<ReviewChange>, LspError> {
        Ok(vec![])
    }

    fn review_format(
        &self,
        _path: &Path,
        _text: &str,
        _version: i64,
    ) -> Result<Vec<ReviewChange>, LspError> {
        Ok(vec![])
    }

    fn review_format_selection(
        &self,
        _path: &Path,
        _text: &str,
        _version: i64,
        _range: Range,
    ) -> Result<Vec<ReviewChange>, LspError> {
        Ok(vec![])
    }

    fn shutdown(&self) {}
}

#[test]
fn from_backend_wraps_in_process_backend_and_filters_sync_versions() {
    let backend = InProcessBackend::new("html");
    let session =
        LanguageServerSession::from_backend(backend.clone(), PathBuf::from("/w"));
    let path = "/w/index.html";
    session
        .sync_document(path.to_owned(), "<p>".to_owned(), 0)
        .unwrap();
    // Same version and stale versions are ignored; the first version normalizes to 1.
    session
        .sync_document(path.to_owned(), "<p>stale".to_owned(), 1)
        .unwrap();
    session
        .sync_document(path.to_owned(), "<p>".to_owned(), 0)
        .unwrap();
    session
        .sync_document(path.to_owned(), "<p>v2".to_owned(), 2)
        .unwrap();
    let synced = backend.synced.lock().unwrap().clone();
    assert_eq!(
        synced,
        vec![
            (PathBuf::from(path), "<p>".to_owned(), 1),
            (PathBuf::from(path), "<p>v2".to_owned(), 2),
        ]
    );

    let hover = block_on(session.hover(path.to_owned(), 3, 4)).expect("hover");
    assert_eq!(hover.contents, "in-process hover 3:4");

    session.close_document(path.to_owned()).unwrap();
    assert_eq!(*backend.closed.lock().unwrap(), vec![PathBuf::from(path)]);

    // Requests on closed documents fail with InvalidDocument.
    let error = block_on(session.hover(path.to_owned(), 0, 0)).expect_err("closed");
    assert!(matches!(error, LspError::InvalidDocument { .. }), "{error:?}");
}

#[test]
fn did_open_uses_per_file_language_id_for_typescript_family() {
    let workspace = TempDir::new("ts-family-lang-id");
    let log = workspace.path.join("lsp.log");
    let recorder = Recorder::new();
    let backend = open_launch(
        &workspace.path,
        "full",
        &log,
        Duration::from_secs(5),
        recorder.clone(),
    );
    let session = LanguageServerSession::from_backend(
        backend as Arc<dyn LanguageBackend>,
        workspace.path.clone(),
    );
    recorder.wait_for_state("ready");

    let cases = [
        ("app.ts", "typescript"),
        ("Button.tsx", "typescriptreact"),
        ("util.js", "javascript"),
        ("Card.jsx", "javascriptreact"),
    ];
    for (file, _) in cases {
        let path = workspace.path.join(file);
        session
            .sync_document(
                path.to_string_lossy().into_owned(),
                "export const x = 1;\n".to_owned(),
                1,
            )
            .expect("sync document");
    }

    let text = wait_for_log(&log, "Card.jsx", Duration::from_secs(5));
    for (file, expected_language_id) in cases {
        let needle = format!("\"languageId\":\"{expected_language_id}\"");
        assert!(
            text.lines().any(|line| {
                line.contains("\"method\":\"didOpen-language\"")
                    && line.contains(file)
                    && line.contains(&needle)
            }),
            "expected {file} to open with {expected_language_id}; log:\n{text}"
        );
    }

    drop(session);
}

#[test]
fn stdio_quick_actions_preserve_numeric_codes_filter_noop_source_actions_and_prioritize_quickfixes() {
    let workspace = TempDir::new("pull-tsgo-actions");
    let log = workspace.path.join("lsp.log");
    let recorder = Recorder::new();
    let backend = open_launch(
        &workspace.path,
        "pull-tsgo",
        &log,
        Duration::from_secs(5),
        recorder.clone(),
    );
    let session = LanguageServerSession::from_backend(
        backend as Arc<dyn LanguageBackend>,
        workspace.path.clone(),
    );
    recorder.wait_for_state("ready");

    let clean_path = workspace.path.join("clean.ts");
    let clean_string = clean_path.to_string_lossy().into_owned();
    session
        .sync_document(clean_string.clone(), "const ok = 1;\n".to_owned(), 1)
        .expect("sync clean");
    recorder.wait_for_diagnostics(|items| {
        items.iter().any(|(item_path, version, diagnostics)| {
            item_path == &clean_string && *version == 1 && diagnostics.is_empty()
        })
    });
    let clean_actions = session
        .quick_actions(clean_string, 0, 0, Vec::new())
        .expect("clean quick actions");
    assert!(
        clean_actions.is_empty(),
        "no-op Organize Imports should be filtered out: {clean_actions:?}"
    );

    let path = workspace.path.join("a.ts");
    let path_string = path.to_string_lossy().into_owned();
    session
        .sync_document(
            path_string.clone(),
            "unused_import missing_bar\n".to_owned(),
            1,
        )
        .expect("sync broken");
    let seen = recorder.wait_for_diagnostics(|items| {
        items.iter().any(|(item_path, version, diagnostics)| {
            item_path == &path_string && *version == 1 && diagnostics.len() == 2
        })
    });
    let (_, _, diagnostics) = seen
        .iter()
        .find(|(item_path, version, _)| item_path == &path_string && *version == 1)
        .expect("reported diagnostics");
    let missing_bar = diagnostics
        .iter()
        .find(|diag| diag.code == "2304")
        .cloned()
        .expect("2304 diagnostic");
    assert!(diagnostics.iter().any(|diag| diag.code == "6133"));

    let actions = session
        .quick_actions(path_string.clone(), 0, 5, vec![missing_bar])
        .expect("quick actions");
    let titles: Vec<&str> = actions.iter().map(|a| a.title.as_str()).collect();
    assert_eq!(
        titles,
        vec![
            "Update import from \"./b\"",
            "Organize Imports",
            "Remove Unused Imports",
        ],
        "expected quickfix first and no-op Sort Imports filtered: {actions:?}"
    );
    assert_eq!(actions[0].description, "quickfix");
    assert_eq!(actions[1].description, "source.organizeImports.ts");
    assert_eq!(actions[2].description, "source.removeUnusedImports.ts");

    let import_changes = session
        .review_action(path_string.clone(), actions[0].payload.clone())
        .expect("review quickfix");
    assert_eq!(import_changes.len(), 1);
    assert!(import_changes[0].after.starts_with("import { bar } from './b';\n"));
    session.validate_review(import_changes).expect("validate quickfix");

    let remove_changes = session
        .review_action(path_string.clone(), actions[2].payload.clone())
        .expect("review source action");
    assert_eq!(remove_changes.len(), 1);
    assert_eq!(remove_changes[0].after, "\n");
    session.validate_review(remove_changes).expect("validate source action");

    // Fallback conversion path when cached diagnostics don't match this version.
    let fallback_path = workspace.path.join("fallback.ts");
    let fallback_string = fallback_path.to_string_lossy().into_owned();
    session
        .sync_document(fallback_string.clone(), "missing_bar\n".to_owned(), 1)
        .expect("sync fallback");
    let synthetic = LanguageDiagnostic {
        code: "2304".to_owned(),
        message: "Cannot find name 'bar'.".to_owned(),
        severity: "error".to_owned(),
        start_line: 0,
        start_column: 0,
        end_line: 0,
        end_column: 11,
    };
    let fallback_actions = session
        .quick_actions(fallback_string, 0, 5, vec![synthetic])
        .expect("fallback quick actions");
    assert!(
        fallback_actions
            .iter()
            .any(|action| action.title == "Update import from \"./b\""),
        "numeric fallback should serialize code 2304 as integer: {fallback_actions:?}"
    );

    drop(session);
}
