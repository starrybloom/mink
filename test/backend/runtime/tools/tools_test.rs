use std::env;
use std::ffi::OsString;
use std::fs;
use std::os::unix::fs::PermissionsExt;
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::{Arc, Condvar, Mutex, MutexGuard};
use std::thread;
use std::time::{Duration, Instant};

use mink_runtime::tools::{ToolListener, WorkspaceTools};

static ENV_LOCK: Mutex<()> = Mutex::new(());
static NEXT_TEMP: AtomicU64 = AtomicU64::new(0);

struct TempDir {
    path: PathBuf,
}

impl TempDir {
    fn new(label: &str) -> Self {
        let id = NEXT_TEMP.fetch_add(1, Ordering::Relaxed);
        let path = env::temp_dir().join(format!("mink-tools-{label}-{}-{id}", std::process::id()));
        fs::create_dir_all(&path).expect("create temp dir");
        Self { path }
    }

    fn path(&self) -> &Path {
        &self.path
    }

    fn child(&self, name: &str) -> PathBuf {
        let path = self.path.join(name);
        fs::create_dir_all(&path).expect("create child dir");
        path
    }

    fn script(&self, dir: &Path, name: &str, body: &str) -> PathBuf {
        fs::create_dir_all(dir).expect("create script dir");
        let path = dir.join(name);
        fs::write(&path, body).expect("write script");
        fs::set_permissions(&path, fs::Permissions::from_mode(0o755))
            .expect("make script executable");
        path
    }
}

impl Drop for TempDir {
    fn drop(&mut self) {
        let _ = fs::remove_dir_all(&self.path);
    }
}

struct PathGuard {
    _guard: MutexGuard<'static, ()>,
    old: Option<OsString>,
}

impl PathGuard {
    fn set(path: impl AsRef<std::ffi::OsStr>) -> Self {
        let guard = ENV_LOCK.lock().unwrap_or_else(|p| p.into_inner());
        let old = env::var_os("PATH");
        unsafe { env::set_var("PATH", path.as_ref()) };
        Self { _guard: guard, old }
    }

    fn prepend(dir: &Path) -> Self {
        let old = env::var_os("PATH").unwrap_or_default();
        let mut value = OsString::from(dir.as_os_str());
        if !old.is_empty() {
            value.push(":");
            value.push(old);
        }
        value.push(":/bin:/usr/bin:/usr/sbin:/sbin");
        Self::set(value)
    }
}

impl Drop for PathGuard {
    fn drop(&mut self) {
        unsafe {
            match &self.old {
                Some(old) => env::set_var("PATH", old),
                None => env::remove_var("PATH"),
            }
        }
    }
}

struct RecordingListener {
    events: Mutex<Vec<(u64, String, String)>>,
    changed: Condvar,
}

impl RecordingListener {
    fn new() -> Arc<Self> {
        Arc::new(Self {
            events: Mutex::new(Vec::new()),
            changed: Condvar::new(),
        })
    }

    fn events(&self) -> Vec<(u64, String, String)> {
        self.events
            .lock()
            .unwrap_or_else(|p| p.into_inner())
            .clone()
    }

    fn count(&self) -> usize {
        self.events.lock().unwrap_or_else(|p| p.into_inner()).len()
    }

    fn wait_until(&self, timeout: Duration, predicate: impl Fn(&[(u64, String, String)]) -> bool) {
        let deadline = Instant::now() + timeout;
        let mut events = self.events.lock().unwrap_or_else(|p| p.into_inner());
        while !predicate(&events) {
            let now = Instant::now();
            if now >= deadline {
                panic!("timed out waiting for events; saw: {events:?}");
            }
            let (guard, _) = self
                .changed
                .wait_timeout(events, deadline.saturating_duration_since(now))
                .unwrap_or_else(|p| p.into_inner());
            events = guard;
        }
    }

    fn wait_terminal(&self, id: u64, timeout: Duration) -> Vec<(String, String)> {
        self.wait_until(timeout, |events| {
            events
                .iter()
                .any(|(event_id, kind, _)| *event_id == id && is_terminal(kind))
        });
        self.terminals(id)
    }

    fn terminals(&self, id: u64) -> Vec<(String, String)> {
        self.events()
            .into_iter()
            .filter(|(event_id, kind, _)| *event_id == id && is_terminal(kind))
            .map(|(_, kind, message)| (kind, message))
            .collect()
    }

    fn for_id(&self, id: u64) -> Vec<(String, String)> {
        self.events()
            .into_iter()
            .filter(|(event_id, _, _)| *event_id == id)
            .map(|(_, kind, message)| (kind, message))
            .collect()
    }
}

impl ToolListener for RecordingListener {
    fn on_tool_event(&self, id: u64, kind: String, message: String) {
        self.events
            .lock()
            .unwrap_or_else(|p| p.into_inner())
            .push((id, kind, message));
        self.changed.notify_all();
    }
}

fn is_terminal(kind: &str) -> bool {
    matches!(kind, "success" | "failure" | "cancelled")
}

fn wait_until(timeout: Duration, mut predicate: impl FnMut() -> bool) -> bool {
    let deadline = Instant::now() + timeout;
    loop {
        if predicate() {
            return true;
        }
        if Instant::now() >= deadline {
            return false;
        }
        thread::sleep(Duration::from_millis(10));
    }
}

fn pid_alive(pid: i32) -> bool {
    unsafe {
        let rc = libc::kill(pid, 0);
        if rc == 0 {
            return true;
        }
        let err = std::io::Error::last_os_error().raw_os_error().unwrap_or(0);
        err == libc::EPERM
    }
}

fn read_pid(path: &Path) -> Option<i32> {
    fs::read_to_string(path)
        .ok()
        .and_then(|text| text.trim().parse::<i32>().ok())
}

const AVAILABLE_DOTNET: &str = r#"#!/bin/sh
if [ "$1" = "--version" ]; then
  echo "10.0.402"
  exit 0
fi
[ "$1" = build ] || exit 2
action=build
for arg in "$@"; do
  [ "$arg" != "-t:Compile" ] || action=check
done
echo "run:$action"
echo "args:$*"
echo "cwd:$(pwd)"
echo "err:$1" >&2
exit 0
"#;

fn long_running_dotnet(dir: &Path) -> String {
    format!(
        r#"#!/bin/sh
if [ "$1" = "--version" ]; then
  echo "10.0.402"
  exit 0
fi
action=build
for arg in "$@"; do
  [ "$arg" != "-t:Compile" ] || action=check
done
echo "$action" > "{log}/$action.arg"
(trap '' TERM; exec sleep 30) &
child=$!
echo "$child" > "{log}/$action.child"
echo "starting-$action"
echo "warn-$action" >&2
wait $child
exit 0
"#,
        log = dir.display()
    )
}

fn make_trusted(temp: &TempDir, workspace: &Path) -> Arc<WorkspaceTools> {
    let storage = temp.path().join("storage");
    let tools = WorkspaceTools::new(
        workspace.to_string_lossy().into_owned(),
        storage.to_string_lossy().into_owned(),
    );
    assert!(tools.grant());
    assert!(tools.is_trusted());
    tools
}

#[test]
fn restricted_workspace_blocks_before_launch_and_trust_is_per_canonical_workspace() {
    let temp = TempDir::new("trust");
    let bin = temp.path().join("bin");
    let marker = temp.path().join("dotnet-ran");
    temp.script(
        &bin,
        "dotnet",
        &format!(
            "#!/bin/sh\nif [ \"$1\" = \"--version\" ]; then echo \"10.0.402\"; exit 0; fi\necho invoked >> \"{}\"\nexit 0\n",
            marker.display()
        ),
    );
    let _path = PathGuard::prepend(&bin);

    let workspace_a = temp.child("a/project");
    let workspace_b = temp.child("b/project");
    let storage = temp.path().join("storage");

    let tools_a = WorkspaceTools::new(
        workspace_a.to_string_lossy().into_owned(),
        storage.to_string_lossy().into_owned(),
    );
    assert!(!tools_a.is_trusted());

    let blocked = tools_a.check_tool();
    assert_eq!(blocked.state, "blocked");
    assert!(blocked.message.to_lowercase().contains("trust"));
    assert!(
        !marker.exists(),
        "restricted capability check must not launch dotnet"
    );

    let listener = RecordingListener::new();
    let id = tools_a.start("build".to_string(), listener.clone());
    assert_eq!(id, 0);
    assert!(
        !marker.exists(),
        "restricted start must not execute project tools"
    );
    let events = listener.events();
    assert!(
        events.iter().any(|(_, kind, message)| {
            kind == "failure"
                && message.to_lowercase().contains("trust")
                && message.contains(&*workspace_a.canonicalize().unwrap().to_string_lossy())
        }),
        "blocked action should explain trust and the workspace: {events:?}"
    );
    assert!(
        !events
            .iter()
            .any(|(_, kind, _)| kind == "success" || kind == "progress"),
        "blocked action must not start: {events:?}"
    );

    // Grant applies only to the exact canonical workspace.
    assert!(tools_a.grant());
    assert!(tools_a.is_trusted());
    assert_eq!(tools_a.check_tool().state, "available");

    let sibling = WorkspaceTools::new(
        workspace_b.to_string_lossy().into_owned(),
        storage.to_string_lossy().into_owned(),
    );
    assert!(!sibling.is_trusted());
    assert_eq!(sibling.check_tool().state, "blocked");

    // Symlinked path canonicalizes to the same workspace decision.
    let link = temp.path().join("project-link");
    std::os::unix::fs::symlink(&workspace_a, &link).unwrap();
    let linked = WorkspaceTools::new(
        link.to_string_lossy().into_owned(),
        storage.to_string_lossy().into_owned(),
    );
    assert!(linked.is_trusted());

    // Reopening reads the persisted decision.
    let reopened = WorkspaceTools::new(
        workspace_a.to_string_lossy().into_owned(),
        storage.to_string_lossy().into_owned(),
    );
    assert!(reopened.is_trusted());

    // Revoking persists restriction across reopen.
    let interrupted = tools_a.revoke().interrupted;
    assert!(interrupted.is_empty());
    assert!(!linked.is_trusted());
    assert!(!reopened.is_trusted());
    assert!(!tools_a.is_trusted());
    let reopened_after_revoke = WorkspaceTools::new(
        workspace_a.to_string_lossy().into_owned(),
        storage.to_string_lossy().into_owned(),
    );
    assert!(!reopened_after_revoke.is_trusted());
}

#[test]
fn build_and_check_run_concurrently_with_independent_streamed_outcomes() {
    let temp = TempDir::new("concurrent");
    let bin = temp.path().join("bin");
    temp.script(&bin, "dotnet", AVAILABLE_DOTNET);
    let _path = PathGuard::prepend(&bin);
    let workspace = temp.child("workspace");
    let tools = make_trusted(&temp, &workspace);

    let build_listener = RecordingListener::new();
    let check_listener = RecordingListener::new();
    let build_id = tools.start("build".to_string(), build_listener.clone());
    let check_id = tools.start("check".to_string(), check_listener.clone());
    assert_ne!(build_id, 0);
    assert_ne!(check_id, 0);
    assert_ne!(build_id, check_id);

    let build_terminal = build_listener.wait_terminal(build_id, Duration::from_secs(5));
    let check_terminal = check_listener.wait_terminal(check_id, Duration::from_secs(5));
    thread::sleep(Duration::from_millis(80));

    assert_eq!(
        build_listener.terminals(build_id),
        build_terminal,
        "build must finish exactly once"
    );
    assert_eq!(
        check_listener.terminals(check_id),
        check_terminal,
        "check must finish exactly once"
    );
    assert_eq!(build_terminal.len(), 1);
    assert_eq!(check_terminal.len(), 1);
    assert_eq!(build_terminal[0].0, "success");
    assert_eq!(check_terminal[0].0, "success");

    let build_events = build_listener.for_id(build_id);
    let check_events = check_listener.for_id(check_id);
    let expected_workspace = workspace.canonicalize().unwrap();
    assert!(
        build_events
            .iter()
            .any(|(kind, message)| { kind == "progress" && message.contains("run:build") }),
        "build progress: {build_events:?}"
    );
    assert!(
        build_events.iter().any(|(kind, message)| {
            kind == "progress" && message.contains(&format!("cwd:{}", expected_workspace.display()))
        }),
        "build runs in workspace: {build_events:?}"
    );
    assert!(
        build_events
            .iter()
            .any(|(kind, message)| kind == "progress" && message.contains("err:build")),
        "stderr should stream: {build_events:?}"
    );
    assert!(
        check_events
            .iter()
            .any(|(kind, message)| { kind == "progress" && message.contains("run:check") }),
        "check progress: {check_events:?}"
    );
    assert!(
        !build_events
            .iter()
            .any(|(_, message)| message.contains("run:check")),
        "operations must not leak events across listeners"
    );
    assert!(
        !check_events
            .iter()
            .any(|(_, message)| message.contains("run:build")),
        "operations must not leak events across listeners"
    );

    // A failing command ends with a single actionable failure event.
    temp.script(
        &bin,
        "dotnet",
        "#!/bin/sh\necho 'error: broken project' >&2\nexit 101\n",
    );
    let fail_listener = RecordingListener::new();
    let fail_id = tools.start("build".to_string(), fail_listener.clone());
    let fail_terminal = fail_listener.wait_terminal(fail_id, Duration::from_secs(5));
    thread::sleep(Duration::from_millis(80));
    assert_eq!(fail_terminal.len(), 1);
    assert_eq!(fail_terminal[0].0, "failure");
    assert!(
        fail_terminal[0].1.contains("broken project") || fail_terminal[0].1.contains("101"),
        "failure should carry detail: {fail_terminal:?}"
    );
    assert_eq!(fail_listener.terminals(fail_id).len(), 1);
}

#[test]
fn cancel_stops_only_selected_process_group_and_publishes_one_outcome() {
    let temp = TempDir::new("cancel");
    let bin = temp.path().join("bin");
    let log = temp.path().join("log");
    fs::create_dir_all(&log).unwrap();
    temp.script(&bin, "dotnet", &long_running_dotnet(&log));
    let _path = PathGuard::prepend(&bin);
    let workspace = temp.child("workspace");
    let tools = make_trusted(&temp, &workspace);

    let build_listener = RecordingListener::new();
    let check_listener = RecordingListener::new();
    let build_id = tools.start("build".to_string(), build_listener.clone());
    let check_id = tools.start("check".to_string(), check_listener.clone());

    assert!(wait_until(Duration::from_secs(3), || {
        read_pid(&log.join("build.child")).is_some() && read_pid(&log.join("check.child")).is_some()
    }));
    let build_child = read_pid(&log.join("build.child")).unwrap();
    let check_child = read_pid(&log.join("check.child")).unwrap();
    assert!(pid_alive(build_child));
    assert!(pid_alive(check_child));

    tools.cancel(build_id);
    let build_terminal = build_listener.wait_terminal(build_id, Duration::from_secs(3));
    assert_eq!(build_terminal.len(), 1);
    assert_eq!(build_terminal[0].0, "cancelled");
    assert!(
        wait_until(Duration::from_secs(3), || !pid_alive(build_child)),
        "cancel must kill the selected operation's whole process group"
    );
    assert!(
        pid_alive(check_child),
        "cancel must not stop a different operation"
    );
    assert!(
        check_listener.terminals(check_id).is_empty(),
        "unrelated operation must still be running"
    );

    tools.cancel(check_id);
    let check_terminal = check_listener.wait_terminal(check_id, Duration::from_secs(3));
    assert_eq!(check_terminal.len(), 1);
    assert_eq!(check_terminal[0].0, "cancelled");
    assert!(wait_until(Duration::from_secs(3), || !pid_alive(
        check_child
    )));

    thread::sleep(Duration::from_millis(100));
    assert_eq!(build_listener.terminals(build_id).len(), 1);
    assert_eq!(check_listener.terminals(check_id).len(), 1);
    // No progress may arrive after the terminal event.
    let build_events = build_listener.for_id(build_id);
    let terminal_index = build_events
        .iter()
        .position(|(kind, _)| kind == "cancelled")
        .unwrap();
    assert_eq!(terminal_index, build_events.len() - 1);

    // Cancelling an unknown id is a no-op.
    tools.cancel(999_999);
}

#[test]
fn normal_exit_racing_cancel_publishes_exactly_one_outcome() {
    let temp = TempDir::new("race");
    let bin = temp.path().join("bin");
    temp.script(&bin, "dotnet", "#!/bin/sh\necho quick\nexit 0\n");
    let _path = PathGuard::prepend(&bin);
    let workspace = temp.child("workspace");
    let tools = make_trusted(&temp, &workspace);

    for _ in 0..12 {
        let listener = RecordingListener::new();
        let id = tools.start("build".to_string(), listener.clone());
        tools.cancel(id);
        listener.wait_terminal(id, Duration::from_secs(3));
        thread::sleep(Duration::from_millis(40));
        let terminals = listener.terminals(id);
        assert_eq!(
            terminals.len(),
            1,
            "normal exit and cancel must publish one outcome: {terminals:?}"
        );
        assert!(matches!(terminals[0].0.as_str(), "success" | "cancelled"));
    }
}

#[test]
fn revoke_stops_active_work_persists_and_rejects_new_launches() {
    let temp = TempDir::new("revoke");
    let bin = temp.path().join("bin");
    let log = temp.path().join("log");
    fs::create_dir_all(&log).unwrap();
    temp.script(&bin, "dotnet", &long_running_dotnet(&log));
    let _path = PathGuard::prepend(&bin);
    let workspace = temp.child("workspace");
    let storage = temp.path().join("storage");
    let tools = WorkspaceTools::new(
        workspace.to_string_lossy().into_owned(),
        storage.to_string_lossy().into_owned(),
    );
    assert!(tools.grant());

    let build_listener = RecordingListener::new();
    let check_listener = RecordingListener::new();
    let build_id = tools.start("build".to_string(), build_listener.clone());
    let second_window = WorkspaceTools::new(
        workspace.display().to_string(),
        storage.display().to_string(),
    );
    let check_id = second_window.start("check".to_string(), check_listener.clone());
    assert!(wait_until(Duration::from_secs(3), || {
        read_pid(&log.join("build.child")).is_some() && read_pid(&log.join("check.child")).is_some()
    }));
    let build_child = read_pid(&log.join("build.child")).unwrap();
    let check_child = read_pid(&log.join("check.child")).unwrap();

    let interrupted = tools.revoke().interrupted;
    assert!(!tools.is_trusted());
    assert!(
        interrupted.contains(&"build".to_string()) && interrupted.contains(&"check".to_string()),
        "revoke reports interrupted actions: {interrupted:?}"
    );

    // A queued/new launch after revocation is rejected and never starts.
    let blocked_listener = RecordingListener::new();
    assert_eq!(
        tools.start("build".to_string(), blocked_listener.clone()),
        0
    );
    assert!(tools.check_tool().state == "blocked");

    let build_terminal = build_listener.wait_terminal(build_id, Duration::from_secs(3));
    let check_terminal = check_listener.wait_terminal(check_id, Duration::from_secs(3));
    assert_eq!(build_terminal.len(), 1);
    assert_eq!(build_terminal[0].0, "cancelled");
    assert_eq!(check_terminal.len(), 1);
    assert_eq!(check_terminal[0].0, "cancelled");
    assert!(wait_until(Duration::from_secs(3), || {
        !pid_alive(build_child) && !pid_alive(check_child)
    }));

    thread::sleep(Duration::from_millis(100));
    assert_eq!(build_listener.terminals(build_id).len(), 1);
    assert_eq!(check_listener.terminals(check_id).len(), 1);
    for events in [
        build_listener.for_id(build_id),
        check_listener.for_id(check_id),
    ] {
        let terminal_index = events
            .iter()
            .position(|(kind, _)| kind == "cancelled")
            .unwrap();
        assert_eq!(terminal_index, events.len() - 1);
    }

    // Second revoke has nothing left to interrupt.
    assert!(tools.revoke().interrupted.is_empty());

    let reopened = WorkspaceTools::new(
        workspace.to_string_lossy().into_owned(),
        storage.to_string_lossy().into_owned(),
    );
    assert!(!reopened.is_trusted());
}

#[test]
fn close_stops_all_owned_processes_ignores_late_output_and_rejects_work() {
    let temp = TempDir::new("close");
    let bin = temp.path().join("bin");
    let log = temp.path().join("log");
    fs::create_dir_all(&log).unwrap();
    temp.script(&bin, "dotnet", &long_running_dotnet(&log));
    let _path = PathGuard::prepend(&bin);
    let workspace = temp.child("workspace");
    let tools = make_trusted(&temp, &workspace);

    let build_listener = RecordingListener::new();
    let check_listener = RecordingListener::new();
    let build_id = tools.start("build".to_string(), build_listener.clone());
    let check_id = tools.start("check".to_string(), check_listener.clone());
    assert!(wait_until(Duration::from_secs(3), || {
        read_pid(&log.join("build.child")).is_some() && read_pid(&log.join("check.child")).is_some()
    }));
    let build_child = read_pid(&log.join("build.child")).unwrap();
    let check_child = read_pid(&log.join("check.child")).unwrap();
    // The script writes its PID file before it prints, and progress arrives on
    // a reader thread, so the PID files do not mean the event was delivered.
    for (id, listener) in [(build_id, &build_listener), (check_id, &check_listener)] {
        listener.wait_until(Duration::from_secs(3), |events| {
            events
                .iter()
                .any(|(event_id, kind, _)| *event_id == id && kind == "progress")
        });
    }

    tools.close();
    let build_len = build_listener.count();
    let check_len = check_listener.count();
    assert!(wait_until(Duration::from_secs(3), || {
        !pid_alive(build_child) && !pid_alive(check_child)
    }));

    // Closing is idempotent and ignores late output afterwards.
    tools.close();
    thread::sleep(Duration::from_millis(250));
    assert_eq!(
        build_listener.count(),
        build_len,
        "no events after close returns"
    );
    assert_eq!(
        check_listener.count(),
        check_len,
        "no events after close returns"
    );
    for (id, listener) in [(build_id, &build_listener), (check_id, &check_listener)] {
        let terminals = listener.terminals(id);
        assert!(
            terminals.len() <= 1,
            "at most one terminal outcome: {terminals:?}"
        );
        if let Some((kind, _)) = terminals.first() {
            assert!(matches!(kind.as_str(), "success" | "failure" | "cancelled"));
        }
    }

    assert_eq!(tools.check_tool().state, "blocked");
    let late_listener = RecordingListener::new();
    assert_eq!(tools.start("build".to_string(), late_listener.clone()), 0);
    thread::sleep(Duration::from_millis(50));
    assert!(
        !late_listener
            .events()
            .iter()
            .any(|(_, kind, _)| kind == "progress" || kind == "success"),
        "closed workspace must not launch work"
    );
}

#[test]
fn check_tool_guards_restricted_and_closed_and_reports_missing_dotnet() {
    let temp = TempDir::new("capability");
    let bin = temp.path().join("bin");
    temp.script(&bin, "dotnet", AVAILABLE_DOTNET);
    let path_guard = PathGuard::prepend(&bin);
    let workspace = temp.child("workspace");
    let storage = temp.path().join("storage");
    let tools = WorkspaceTools::new(
        workspace.to_string_lossy().into_owned(),
        storage.to_string_lossy().into_owned(),
    );

    let blocked = tools.check_tool();
    assert_eq!(blocked.state, "blocked");
    assert!(blocked.message.to_lowercase().contains("trust"));

    // Granting persists and allows probing.
    assert!(tools.grant());
    let available = tools.check_tool();
    assert_eq!(available.state, "available");
    assert!(available.message.contains(".NET SDK"));

    // A fresh probe reflects the current PATH rather than a cached result.
    let empty = temp.child("empty");
    drop(path_guard);
    let _missing_path = PathGuard::set(empty.as_os_str());
    let missing = tools.check_tool();
    assert_eq!(missing.state, "missing");
    assert!(
        missing.message.to_lowercase().contains("install")
            || missing.message.contains("dotnet.microsoft.com"),
        "missing tool should be actionable: {}",
        missing.message
    );

    let listener = RecordingListener::new();
    let id = tools.start("build".to_string(), listener.clone());
    assert_ne!(id, 0);
    let terminal = listener.wait_terminal(id, Duration::from_secs(5));
    assert_eq!(terminal.len(), 1);
    assert_eq!(terminal[0].0, "failure");
    assert!(
        terminal[0].1.to_lowercase().contains("install")
            || terminal[0].1.contains("dotnet.microsoft.com")
            || terminal[0].1.to_lowercase().contains("path"),
        "missing tool failure should be actionable: {terminal:?}"
    );
    thread::sleep(Duration::from_millis(50));
    assert_eq!(listener.terminals(id).len(), 1);

    // Unsupported actions are rejected without launching anything.
    let unsupported = RecordingListener::new();
    assert_eq!(tools.start("publish".to_string(), unsupported.clone()), 0);

    tools.close();
    let closed = tools.check_tool();
    assert_eq!(closed.state, "blocked");
    assert!(closed.message.to_lowercase().contains("closed"));
}

#[test]
fn revocation_stops_a_running_probe() {
    let temp = TempDir::new("probe-revoke");
    let bin = temp.path().join("bin");
    let pid = temp.path().join("pid");
    temp.script(
        &bin,
        "dotnet",
        &format!("#!/bin/sh\necho $$ > '{}'\nexec sleep 30\n", pid.display()),
    );
    let _path = PathGuard::prepend(&bin);
    let tools = make_trusted(&temp, &temp.child("workspace"));
    let probe = Arc::clone(&tools);
    let worker = thread::spawn(move || probe.check_tool());
    assert!(wait_until(Duration::from_secs(3), || read_pid(&pid).is_some()));
    assert!(tools.revoke().persisted);
    assert!(!pid_alive(read_pid(&pid).unwrap()));
    assert_ne!(worker.join().unwrap().state, "available");
}

#[test]
fn targets_the_opened_project_and_resolves_sdk_in_its_directory() {
    let temp = TempDir::new("target");
    let bin = temp.path().join("bin");
    temp.script(&bin, "dotnet", AVAILABLE_DOTNET);
    let _path = PathGuard::prepend(&bin);
    let folder = temp.child("workspace");
    let project = folder.join("Selected App.csproj");
    fs::write(&project, "<Project />").unwrap();
    let tools = make_trusted(&temp, &project);
    let listener = RecordingListener::new();
    let id = tools.start("check".into(), listener.clone());
    assert_eq!(
        listener.wait_terminal(id, Duration::from_secs(3))[0].0,
        "success"
    );
    let events = listener.for_id(id);
    assert!(
        events
            .iter()
            .any(|(_, line)| line.contains("Selected App.csproj"))
    );
    assert!(events.iter().any(|(_, line)| line.contains("-t:Compile")));
    temp.script(&bin, "dotnet", "#!/bin/sh\n[ -f global.json ] || exit 1\necho 'Requested SDK version: 99.0.100' >&2\nexit 155\n");
    fs::write(folder.join("global.json"), "{}").unwrap();
    let status = tools.check_tool();
    assert_eq!(status.state, "incompatible");
    assert!(status.message.contains("99.0.100"));
}

#[test]
fn project_trust_is_remembered_without_trusting_sibling_projects_or_the_folder() {
    let temp = TempDir::new("project-trust");
    let folder = temp.child("workspace");
    let project = folder.join("Selected.csproj");
    let other = folder.join("Other.sln");
    fs::write(&project, "<Project />").unwrap();
    fs::write(&other, "").unwrap();
    let open = |path: &Path| WorkspaceTools::new(
        path.to_string_lossy().into_owned(),
        temp.path().join("storage").to_string_lossy().into_owned(),
    );
    let first = open(&project);
    let sibling = open(&other);
    assert!(first.grant());
    assert!(open(&project).is_trusted());
    assert!(!sibling.is_trusted());
    assert!(!open(&folder).is_trusted());
    assert!(open(&folder).grant());
    assert!(!open(&other).is_trusted());
    fs::remove_file(&project).unwrap();
    fs::create_dir(&project).unwrap();
    assert!(!open(&project).is_trusted());
    fs::remove_dir(&project).unwrap();
    fs::write(&project, "<Project />").unwrap();
    assert!(first.revoke().persisted);
    assert!(!open(&project).is_trusted());
    assert!(open(&folder).is_trusted());
}

#[test]
fn settings_lists_and_revokes_exact_grants_even_after_a_project_moves() {
    use mink_runtime::tools::{revoke_workspace_trust, trusted_workspaces};
    let temp = TempDir::new("settings-trust");
    let folder = temp.child("workspace");
    let project = folder.join("Selected.csproj");
    fs::write(&project, "<Project />").unwrap();
    let storage = temp.path().join("storage").to_string_lossy().into_owned();
    let open = |path: &Path| WorkspaceTools::new(path.to_string_lossy().into_owned(), storage.clone());
    let first = open(&project);
    let second = open(&project);
    let parent = open(&folder);
    assert!(first.grant() && parent.grant());
    fs::remove_file(&project).unwrap();
    let grants = trusted_workspaces(storage.clone());
    assert_eq!(grants.len(), 2);
    let file = grants.into_iter().find(|grant| grant.is_project).unwrap();
    assert_eq!(file.path, folder.canonicalize().unwrap().join("Selected.csproj").to_string_lossy());
    assert!(revoke_workspace_trust(storage.clone(), file));
    assert!(!first.is_trusted() && !second.is_trusted());
    assert!(parent.is_trusted());
    assert_eq!(trusted_workspaces(storage).len(), 1);
}
