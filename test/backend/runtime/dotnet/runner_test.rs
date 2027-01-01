// Tests for dotnet::runner (#95, #96, #97, #98, #99).

use std::env;
use std::ffi::OsString;
use std::fs;
use std::os::unix::fs::PermissionsExt;
use std::path::{Path, PathBuf};
use std::process::{Command, Stdio};
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::{Arc, Condvar, Mutex, MutexGuard};
use std::thread;
use std::time::{Duration, Instant};

use mink_runtime::dotnet::runner::{
    DotnetBuildRequest, DotnetOperationStartResult, DotnetRestoreRequest, DotnetRunRequest,
};
use mink_runtime::dotnet::targets::{DotnetConfiguration, DotnetTargetKind};
use mink_runtime::events::{
    DotnetBuildProblemsUpdated, DotnetOperationKind, DotnetOperationSnapshot,
    DotnetOperationState, Event, subscribe, unsubscribe,
};
use mink_runtime::tools::WorkspaceTools;

static NEXT_TEMP: AtomicU64 = AtomicU64::new(0);
static DOTNET_PATH_LOCK: Mutex<()> = Mutex::new(());

struct TempDir {
    path: PathBuf,
}

impl TempDir {
    fn new(label: &str) -> Self {
        let id = NEXT_TEMP.fetch_add(1, Ordering::Relaxed);
        let path = env::temp_dir().join(format!(
            "mink-runner-{label}-{}-{id}",
            std::process::id()
        ));
        let _ = fs::remove_dir_all(&path);
        fs::create_dir_all(&path).expect("create temp dir");
        Self {
            path: fs::canonicalize(&path).unwrap_or(path),
        }
    }

    fn path(&self) -> &Path {
        &self.path
    }

    fn child(&self, name: &str) -> PathBuf {
        let path = self.path.join(name);
        fs::create_dir_all(&path).expect("create child dir");
        path
    }

    fn write(&self, relative: &str, contents: impl AsRef<[u8]>) -> PathBuf {
        let path = self.path.join(relative);
        if let Some(parent) = path.parent() {
            fs::create_dir_all(parent).expect("create parent");
        }
        fs::write(&path, contents).expect("write file");
        path
    }

    fn script(&self, relative: &str, body: &str) -> PathBuf {
        let path = self.write(relative, body);
        fs::set_permissions(&path, fs::Permissions::from_mode(0o755))
            .expect("make executable");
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
    fn lock_only() -> Self {
        let guard = DOTNET_PATH_LOCK
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        let old = env::var_os("PATH");
        Self { _guard: guard, old }
    }

    fn prepend(dir: &Path) -> Self {
        let guard = DOTNET_PATH_LOCK
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        let old = env::var_os("PATH");
        let mut value = OsString::from(dir.as_os_str());
        if let Some(old) = &old
            && !old.is_empty()
        {
            value.push(":");
            value.push(old);
        }
        value.push(":/bin:/usr/bin:/usr/sbin:/sbin");
        unsafe { env::set_var("PATH", value) };
        Self { _guard: guard, old }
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

struct EventRecorder {
    events: Mutex<Vec<Event>>,
    changed: Condvar,
    subscription: AtomicU64,
}

impl EventRecorder {
    fn new() -> Arc<Self> {
        let recorder = Arc::new(Self {
            events: Mutex::new(Vec::new()),
            changed: Condvar::new(),
            subscription: AtomicU64::new(0),
        });
        let weak = Arc::downgrade(&recorder);
        let id = subscribe(move |event| {
            let Some(recorder) = weak.upgrade() else {
                return;
            };
            recorder
                .events
                .lock()
                .unwrap_or_else(|poisoned| poisoned.into_inner())
                .push(event.clone());
            recorder.changed.notify_all();
        });
        recorder.subscription.store(id, Ordering::Relaxed);
        recorder
    }

    fn events(&self) -> Vec<Event> {
        self.events
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
            .clone()
    }

    fn events_for(&self, workspace_path: &str) -> Vec<Event> {
        self.events()
            .into_iter()
            .filter(|event| event_workspace(event) == Some(workspace_path))
            .collect()
    }

    fn wait_for(&self, timeout: Duration, predicate: impl Fn(&[Event]) -> bool) -> Vec<Event> {
        let deadline = Instant::now() + timeout;
        let mut events = self
            .events
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        while !predicate(&events) {
            let now = Instant::now();
            if now >= deadline {
                panic!("timed out waiting for events; saw: {events:?}");
            }
            let (guard, _) = self
                .changed
                .wait_timeout(events, deadline.saturating_duration_since(now))
                .unwrap_or_else(|poisoned| poisoned.into_inner());
            events = guard;
        }
        events.clone()
    }

    fn wait_operation_state(
        &self,
        workspace_path: &str,
        operation_id: u64,
        state: DotnetOperationState,
        timeout: Duration,
    ) -> DotnetOperationSnapshot {
        self.wait_for(timeout, |events| {
            events.iter().any(|event| {
                matches!(
                    event,
                    Event::DotnetOperationChanged(snapshot)
                        if snapshot.workspace_path == workspace_path
                            && snapshot.operation_id == operation_id
                            && snapshot.state == state
                )
            })
        });
        self.operation_states(workspace_path, operation_id)
            .into_iter()
            .find(|snapshot| snapshot.state == state)
            .expect("matching operation state")
    }

    fn operation_states(&self, workspace_path: &str, operation_id: u64) -> Vec<DotnetOperationSnapshot> {
        self.events()
            .into_iter()
            .filter_map(|event| match event {
                Event::DotnetOperationChanged(snapshot)
                    if snapshot.workspace_path == workspace_path
                        && snapshot.operation_id == operation_id =>
                {
                    Some(snapshot)
                }
                _ => None,
            })
            .collect()
    }

    fn output_events(&self, workspace_path: &str, operation_id: u64) -> Vec<String> {
        self.events()
            .into_iter()
            .filter_map(|event| match event {
                Event::DotnetOutputAppended(output)
                    if output.workspace_path == workspace_path
                        && output.operation_id == operation_id =>
                {
                    Some(output.line)
                }
                _ => None,
            })
            .collect()
    }

    fn build_problem_events(
        &self,
        workspace_path: &str,
        operation_id: u64,
    ) -> Vec<DotnetBuildProblemsUpdated> {
        self.events()
            .into_iter()
            .filter_map(|event| match event {
                Event::DotnetBuildProblemsUpdated(update)
                    if update.workspace_path == workspace_path
                        && update.operation_id == operation_id =>
                {
                    Some(update)
                }
                _ => None,
            })
            .collect()
    }
}

impl Drop for EventRecorder {
    fn drop(&mut self) {
        let id = self.subscription.load(Ordering::Relaxed);
        if id != 0 {
            let _ = unsubscribe(id);
        }
    }
}

fn event_workspace(event: &Event) -> Option<&str> {
    match event {
        Event::DotnetOperationChanged(snapshot) => Some(&snapshot.workspace_path),
        Event::DotnetOutputAppended(output) => Some(&output.workspace_path),
        Event::DotnetBuildProblemsUpdated(update) => Some(&update.workspace_path),
        _ => None,
    }
}

fn is_terminal(state: DotnetOperationState) -> bool {
    matches!(
        state,
        DotnetOperationState::Succeeded
            | DotnetOperationState::Failed
            | DotnetOperationState::Cancelled
            | DotnetOperationState::Exited
            | DotnetOperationState::Stopped
            | DotnetOperationState::LaunchFailed
    )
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
        let error = std::io::Error::last_os_error()
            .raw_os_error()
            .unwrap_or(0);
        error == libc::EPERM
    }
}

fn read_pid(path: &Path) -> Option<i32> {
    fs::read_to_string(path)
        .ok()
        .and_then(|text| text.trim().parse::<i32>().ok())
}

fn workspace_string(workspace: &Path) -> String {
    workspace.to_string_lossy().into_owned()
}

fn make_tools(temp: &TempDir, workspace: &Path, trusted: bool) -> Arc<WorkspaceTools> {
    let storage = temp.path().join("storage");
    let tools = WorkspaceTools::new(
        workspace_string(workspace),
        storage.to_string_lossy().into_owned(),
    );
    if trusted {
        assert!(tools.grant());
    }
    tools
}

fn project_xml(output_type: &str, framework: &str) -> String {
    format!(
        r#"<Project Sdk="Microsoft.NET.Sdk">
  <PropertyGroup>
    <OutputType>{output_type}</OutputType>
    <TargetFramework>{framework}</TargetFramework>
  </PropertyGroup>
</Project>
"#
    )
}

fn write_fake_dotnet(bin: &Path, body: &str) -> PathBuf {
    fs::create_dir_all(bin).expect("create bin dir");
    let path = bin.join("dotnet");
    fs::write(&path, format!("#!/bin/sh\n{body}\n")).expect("write fake dotnet");
    fs::set_permissions(&path, fs::Permissions::from_mode(0o755))
        .expect("make fake dotnet executable");
    path
}

fn transcript_lines(tools: &WorkspaceTools, id: u64) -> Vec<String> {
    tools
        .get_operation_transcript(id)
        .expect("transcript")
        .lines
        .into_iter()
        .map(|line| line.text)
        .collect()
}

fn assert_terminals_once(recorder: &EventRecorder, workspace: &str, id: u64) -> Vec<DotnetOperationSnapshot> {
    recorder.operation_states(workspace, id)
        .into_iter()
        .filter(|snapshot| is_terminal(snapshot.state.clone()))
        .collect()
}

#[test]
fn untrusted_workspace_rejects_operations_but_inspections_work_offline() {
    let temp = TempDir::new("untrusted");
    let workspace = temp.child("workspace");
    let app = temp.write("workspace/App/App.csproj", project_xml("Exe", "net9.0"));
    temp.write(
        "workspace/App/Properties/launchSettings.json",
        br#"{"profiles":{"App":{"commandName":"Project"}}}"#,
    );
    let bin = temp.path().join("bin");
    let marker = temp.path().join("dotnet-ran");
    write_fake_dotnet(
        &bin,
        &format!("echo invoked >> '{}'\nexit 0", marker.display()),
    );
    let _path = PathGuard::prepend(&bin);
    let tools = make_tools(&temp, &workspace, false);

    let targets = tools.discover_targets();
    assert!(
        targets
            .targets
            .iter()
            .any(|target| target.path == app.to_string_lossy().replace('\\', "/")),
        "offline discovery works while restricted: {targets:?}"
    );
    let profiles = tools.inspect_launch_profiles(app.to_string_lossy().into_owned());
    assert!(
        profiles.profiles.iter().any(|profile| profile.name == "App"),
        "offline profile inspection works while restricted: {profiles:?}"
    );

    let restore = tools.start_restore(DotnetRestoreRequest {
        target_path: app.to_string_lossy().into_owned(),
        target_name: "App".into(),
        framework: Some("net9.0".into()),
    });
    assert!(!restore.started);
    assert_eq!(restore.operation_id, 0);
    assert!(restore.snapshot.is_none());
    assert!(
        restore
            .rejection_reason
            .as_deref()
            .is_some_and(|reason| reason.to_lowercase().contains("restricted")
                || reason.to_lowercase().contains("trust")),
        "restore rejection: {:?}",
        restore.rejection_reason
    );

    let build = tools.start_build(DotnetBuildRequest {
        target_path: app.to_string_lossy().into_owned(),
        target_name: "App".into(),
        target_kind: DotnetTargetKind::Project,
        configuration: DotnetConfiguration::Debug,
        framework: Some("net9.0".into()),
    });
    assert!(!build.started);
    assert_eq!(build.operation_id, 0);
    let run = tools.start_run(DotnetRunRequest {
        project_path: app.to_string_lossy().into_owned(),
        configuration: DotnetConfiguration::Debug,
        framework: Some("net9.0".into()),
        profile_name: Some("App".into()),
    });
    assert!(!run.started);
    assert_eq!(run.operation_id, 0);
    assert!(run.profile_error.is_none());
    thread::sleep(Duration::from_millis(80));
    assert!(
        !marker.exists(),
        "restricted and offline calls must never launch dotnet"
    );
}

#[test]
fn restore_targets_only_chosen_target_and_never_builds_on_failure_or_cancel() {
    let temp = TempDir::new("restore");
    let workspace = temp.child("workspace");
    let app = temp.write("workspace/App/App.csproj", project_xml("Exe", "net9.0"));
    let bin = temp.path().join("bin");
    let log = temp.path().join("dotnet.log");
    write_fake_dotnet(
        &bin,
        &format!("echo \"$*\" >> '{}'\nif [ \"$1\" = restore ]; then exit 7; fi\nexit 0", log.display()),
    );
    let _path = PathGuard::prepend(&bin);
    let tools = make_tools(&temp, &workspace, true);
    let ws = workspace_string(&workspace);
    let recorder = EventRecorder::new();

    // Opening a workspace and discovering targets never triggers restore.
    let _ = tools.discover_targets();
    thread::sleep(Duration::from_millis(80));
    assert!(
        !log.exists(),
        "opening a workspace must not trigger restore or build"
    );

    let started = tools.start_restore(DotnetRestoreRequest {
        target_path: app.to_string_lossy().into_owned(),
        target_name: "App".into(),
        framework: Some("net9.0".into()),
    });
    assert!(started.started, "restore should start: {started:?}");
    assert_ne!(started.operation_id, 0);
    let snapshot = started.snapshot.expect("start snapshot");
    assert_eq!(snapshot.kind, DotnetOperationKind::Restore);
    assert_eq!(snapshot.captured_target_name, "App");
    assert_eq!(snapshot.captured_configuration, None);
    assert_eq!(snapshot.captured_framework.as_deref(), Some("net9.0"));

    let terminal =
        recorder.wait_operation_state(&ws, started.operation_id, DotnetOperationState::Failed, Duration::from_secs(5));
    assert_eq!(terminal.exit_code, Some(7));
    assert_eq!(terminal.captured_configuration, None);
    thread::sleep(Duration::from_millis(80));
    assert_eq!(
        assert_terminals_once(&recorder, &ws, started.operation_id).len(),
        1,
        "failed restore must settle exactly once"
    );
    let log_text = fs::read_to_string(&log).expect("log");
    let lines: Vec<&str> = log_text.lines().collect();
    assert_eq!(lines.len(), 1, "only restore should run: {lines:?}");
    assert!(
        lines[0].starts_with("restore ") && lines[0].contains("-nr:false"),
        "restore args: {lines:?}"
    );
    assert!(!lines[0].contains("build"), "restore must not trigger build");

    // A cancelled restore settles as Cancelled and also never triggers a build.
    let pid_file = temp.path().join("restore.pid");
    write_fake_dotnet(
        &bin,
        &format!(
            "echo \"$*\" >> '{}'\nif [ \"$1\" = restore ]; then echo $$ > '{}'; echo restoring; sleep 30; fi\nexit 0",
            log.display(),
            pid_file.display()
        ),
    );
    let second = tools.start_restore(DotnetRestoreRequest {
        target_path: app.to_string_lossy().into_owned(),
        target_name: "App".into(),
        framework: None,
    });
    assert!(second.started);
    assert!(wait_until(Duration::from_secs(3), || read_pid(&pid_file).is_some()));
    tools.cancel_operation(second.operation_id);
    let cancelled = recorder.wait_operation_state(
        &ws,
        second.operation_id,
        DotnetOperationState::Cancelled,
        Duration::from_secs(3),
    );
    assert_eq!(cancelled.summary_message, "Restore cancelled by user.");
    assert!(wait_until(Duration::from_secs(3), || !pid_alive(
        read_pid(&pid_file).unwrap()
    )));
    thread::sleep(Duration::from_millis(80));
    assert_eq!(assert_terminals_once(&recorder, &ws, second.operation_id).len(), 1);
    let log_text = fs::read_to_string(&log).expect("log");
    assert!(
        log_text.lines().all(|line| !line.starts_with("build ")),
        "restore failure/cancel must never build: {log_text}"
    );
}

#[test]
fn build_uses_project_and_solution_arguments_captures_target_and_has_distinct_terminal_states() {
    let temp = TempDir::new("build-args");
    let workspace = temp.child("workspace");
    let app = temp.write("workspace/Harbor.App/Harbor.App.csproj", project_xml("Exe", "net9.0"));
    let sln = temp.write(
        "workspace/Harbor.sln",
        "Microsoft Visual Studio Solution File, Format Version 12.00\n",
    );
    let bin = temp.path().join("bin");
    let log = temp.path().join("dotnet.log");
    write_fake_dotnet(
        &bin,
        &format!(
            "echo \"$*\" >> '{}'\nif [ -f \"$(dirname \"$0\")/slow\" ]; then sleep 0.3; fi\nexit \"$(cat \"$(dirname \"$0\")/exit\" 2>/dev/null || echo 0)\"",
            log.display()
        ),
    );
    let _path = PathGuard::prepend(&bin);
    let tools = make_tools(&temp, &workspace, true);
    let ws = workspace_string(&workspace);
    let recorder = EventRecorder::new();
    let app_str = app.to_string_lossy().into_owned();
    let sln_str = sln.to_string_lossy().into_owned();
    let targets = tools.discover_targets();
    let app_target = targets
        .targets
        .iter()
        .find(|target| target.path == app_str.replace('\\', "/"))
        .cloned()
        .expect("app target");
    let sln_target = targets
        .targets
        .iter()
        .find(|target| target.path == sln_str.replace('\\', "/"))
        .cloned()
        .expect("solution target");
    assert_eq!(app_target.kind, DotnetTargetKind::Project);
    assert_eq!(sln_target.kind, DotnetTargetKind::Solution);

    let chosen = tools.select_target(
        None,
        app_target.id.clone(),
        DotnetConfiguration::Release,
        Some("net9.0".into()),
    );
    assert!(chosen.is_valid);

    let started = tools.start_build(DotnetBuildRequest {
        target_path: app_str.clone(),
        target_name: "Harbor.App".into(),
        target_kind: DotnetTargetKind::Project,
        configuration: DotnetConfiguration::Release,
        framework: Some("net9.0".into()),
    });
    assert!(started.started);
    let start_snapshot = started.snapshot.clone().expect("snapshot");
    assert_eq!(start_snapshot.captured_configuration.as_deref(), Some("Release"));
    assert_eq!(start_snapshot.captured_framework.as_deref(), Some("net9.0"));

    // Change the picker mid-build: the in-flight operation keeps its captured target.
    let changed = tools.select_target(
        Some(mink_runtime::dotnet::targets::DotnetTargetSelection {
            target_id: app_target.id.clone(),
            configuration: DotnetConfiguration::Release,
            framework: Some("net9.0".into()),
        }),
        sln_target.id.clone(),
        DotnetConfiguration::Debug,
        None,
    );
    assert!(changed.is_valid);
    let succeeded = recorder.wait_operation_state(
        &ws,
        started.operation_id,
        DotnetOperationState::Succeeded,
        Duration::from_secs(5),
    );
    assert_eq!(succeeded.summary_message, "Build succeeded.  0 warning(s), 0 error(s).");
    assert_eq!(succeeded.captured_target_name, "Harbor.App");
    assert_eq!(succeeded.captured_target_path, app_str);
    let listed = tools.list_operations();
    assert!(
        listed.iter().all(|op| op.operation_id != started.operation_id),
        "completed operation should not stay active: {listed:?}"
    );
    let project_args = fs::read_to_string(&log).expect("log");
    let project_line = project_args.lines().next().expect("project build line");
    assert_eq!(
        project_line,
        format!("build {app_str} -c Release -f net9.0 -nr:false -p:UseSharedCompilation=false")
    );

    // Solution builds omit -f even if a framework was supplied.
    fs::remove_file(&log).unwrap();
    let solution_build = tools.start_build(DotnetBuildRequest {
        target_path: sln_str.clone(),
        target_name: "Harbor.sln".into(),
        target_kind: DotnetTargetKind::Solution,
        configuration: DotnetConfiguration::Release,
        framework: Some("net9.0".into()),
    });
    assert!(solution_build.started);
    recorder.wait_operation_state(
        &ws,
        solution_build.operation_id,
        DotnetOperationState::Succeeded,
        Duration::from_secs(5),
    );
    let solution_args = fs::read_to_string(&log).expect("log");
    let solution_line = solution_args.lines().next().expect("solution build line");
    assert_eq!(
        solution_line,
        format!("build {sln_str} -c Release -nr:false -p:UseSharedCompilation=false")
    );
    assert!(!solution_line.contains(" -f "));

    // Failed build has its own terminal state and summary.
    fs::write(bin.join("exit"), "2").unwrap();
    let failed = tools.start_build(DotnetBuildRequest {
        target_path: sln_str.clone(),
        target_name: "Harbor.sln".into(),
        target_kind: DotnetTargetKind::Solution,
        configuration: DotnetConfiguration::Debug,
        framework: None,
    });
    let failed_snapshot = recorder.wait_operation_state(
        &ws,
        failed.operation_id,
        DotnetOperationState::Failed,
        Duration::from_secs(5),
    );
    assert_eq!(failed_snapshot.summary_message, "Build failed.  0 error(s), 0 warning(s).");
    assert_eq!(failed_snapshot.exit_code, Some(2));

    // Cancelled build has a distinct terminal state and summary.
    fs::remove_file(bin.join("exit")).unwrap();
    fs::write(bin.join("slow"), "").unwrap();
    let cancelled = tools.start_build(DotnetBuildRequest {
        target_path: app_str.clone(),
        target_name: "Harbor.App".into(),
        target_kind: DotnetTargetKind::Project,
        configuration: DotnetConfiguration::Debug,
        framework: Some("net9.0".into()),
    });
    thread::sleep(Duration::from_millis(80));
    tools.cancel_operation(cancelled.operation_id);
    let cancelled_snapshot = recorder.wait_operation_state(
        &ws,
        cancelled.operation_id,
        DotnetOperationState::Cancelled,
        Duration::from_secs(5),
    );
    assert_eq!(cancelled_snapshot.summary_message, "Build cancelled by user.");
    thread::sleep(Duration::from_millis(60));
    for id in [started.operation_id, solution_build.operation_id, failed.operation_id, cancelled.operation_id] {
        assert_eq!(assert_terminals_once(&recorder, &ws, id).len(), 1, "op {id} terminal once");
    }
}

#[test]
fn build_streams_deduped_problems_and_clean_rebuild_clears_only_that_target() {
    let temp = TempDir::new("diagnostics");
    let workspace = temp.child("workspace");
    let app = temp.write("workspace/src/App/App.csproj", project_xml("Exe", "net9.0"));
    let other = temp.write("workspace/src/Other/Other.csproj", project_xml("Exe", "net9.0"));
    let bin = temp.path().join("bin");
    let script = temp.path().join("dotnet-body.sh");
    write_fake_dotnet(&bin, &format!("exec /bin/sh '{}' \"$@\"", script.display()));
    let _path = PathGuard::prepend(&bin);
    let tools = make_tools(&temp, &workspace, true);
    let ws = workspace_string(&workspace);
    let recorder = EventRecorder::new();
    let app_str = app.to_string_lossy().into_owned();
    let other_str = other.to_string_lossy().into_owned();

    let warning = "src/App/Program.cs(10,5): warning CS8602: Dereference of a possibly null reference. [src/App/App.csproj::TargetFramework=net9.0]";
    let error = "src/App/Program.cs(20,5): error CS0103: The name 'missing' does not exist. [src/App/App.csproj::TargetFramework=net9.0]";
    fs::write(
        &script,
        format!(
            "#!/bin/sh\necho 'unrecognized build chatter'\necho '{}'\necho '{}'\necho '{}'\nexit 1\n",
            warning, error, error
        ),
    )
    .unwrap();
    fs::set_permissions(&script, fs::Permissions::from_mode(0o755)).unwrap();

    let broken = tools.start_build(DotnetBuildRequest {
        target_path: app_str.clone(),
        target_name: "App".into(),
        target_kind: DotnetTargetKind::Project,
        configuration: DotnetConfiguration::Debug,
        framework: Some("net9.0".into()),
    });
    let broken_terminal = recorder.wait_operation_state(
        &ws,
        broken.operation_id,
        DotnetOperationState::Failed,
        Duration::from_secs(5),
    );
    assert_eq!(broken_terminal.error_count, 1);
    assert_eq!(broken_terminal.warning_count, 1);
    let problems = recorder.build_problem_events(&ws, broken.operation_id);
    let incremental: Vec<&DotnetBuildProblemsUpdated> =
        problems.iter().filter(|update| !update.is_final).collect();
    assert_eq!(incremental.len(), 2, "duplicates must be deduped: {problems:?}");
    assert_eq!(incremental[0].diagnostics.len(), 1);
    assert_eq!(incremental[1].diagnostics.len(), 2);
    for update in incremental {
        assert_eq!(update.cleared_previous_count, 0);
        assert_eq!(update.target_path, app_str);
        assert_eq!(update.framework.as_deref(), Some("net9.0"));
        assert_eq!(update.target_display, "App · net9.0");
        let first = &update.diagnostics[0];
        assert_eq!(first.severity, "warning");
        assert_eq!(first.code, "CS8602");
        assert_eq!(first.project_name, "App");
        assert_eq!(first.framework.as_deref(), Some("net9.0"));
        assert_eq!(first.line, 10);
        assert_eq!(first.column, 5);
        assert!(first.file_path.ends_with("src/App/Program.cs"));
    }
    let final_update = problems.last().expect("final update");
    assert!(final_update.is_final);
    assert_eq!(final_update.cleared_previous_count, 0);
    assert_eq!(final_update.diagnostics.len(), 2);
    let lines = transcript_lines(&tools, broken.operation_id);
    assert!(lines.iter().any(|line| line == "unrecognized build chatter"), "{lines:?}");

    // Seed a second target, then clean-rebuild the first: only the first target clears.
    fs::write(
        &script,
        "#!/bin/sh\necho 'src/Other/Program.cs(3,1): warning CS0168: Unused variable. [src/Other/Other.csproj::TargetFramework=net9.0]'\nexit 0\n",
    )
    .unwrap();
    let other_build = tools.start_build(DotnetBuildRequest {
        target_path: other_str.clone(),
        target_name: "Other".into(),
        target_kind: DotnetTargetKind::Project,
        configuration: DotnetConfiguration::Debug,
        framework: Some("net9.0".into()),
    });
    recorder.wait_operation_state(
        &ws,
        other_build.operation_id,
        DotnetOperationState::Succeeded,
        Duration::from_secs(5),
    );

    fs::write(&script, "#!/bin/sh\necho 'clean build output'\nexit 0\n").unwrap();
    let clean = tools.start_build(DotnetBuildRequest {
        target_path: app_str.clone(),
        target_name: "App".into(),
        target_kind: DotnetTargetKind::Project,
        configuration: DotnetConfiguration::Debug,
        framework: Some("net9.0".into()),
    });
    let clean_terminal = recorder.wait_operation_state(
        &ws,
        clean.operation_id,
        DotnetOperationState::Succeeded,
        Duration::from_secs(5),
    );
    assert_eq!(clean_terminal.summary_message, "Build succeeded.  0 warning(s), 0 error(s).");
    let clean_problems = recorder.build_problem_events(&ws, clean.operation_id);
    let clean_final = clean_problems.last().expect("clean final update");
    assert!(clean_final.is_final);
    assert_eq!(clean_final.cleared_previous_count, 2);
    assert!(clean_final.diagnostics.is_empty());

    // Cleaning the second target still clears its own prior diagnostic.
    let other_clean = tools.start_build(DotnetBuildRequest {
        target_path: other_str.clone(),
        target_name: "Other".into(),
        target_kind: DotnetTargetKind::Project,
        configuration: DotnetConfiguration::Debug,
        framework: Some("net9.0".into()),
    });
    recorder.wait_operation_state(
        &ws,
        other_clean.operation_id,
        DotnetOperationState::Succeeded,
        Duration::from_secs(5),
    );
    let other_final = recorder
        .build_problem_events(&ws, other_clean.operation_id)
        .pop()
        .expect("other final update");
    assert_eq!(other_final.cleared_previous_count, 1);
    assert!(other_final.diagnostics.is_empty());
}

#[test]
fn concurrent_build_and_run_have_separate_ordered_transcripts() {
    let temp = TempDir::new("concurrent-run");
    let workspace = temp.child("workspace");
    let app = temp.write("workspace/App/App.csproj", project_xml("Exe", "net9.0"));
    let dll = temp.write("workspace/App/bin/Debug/net9.0/App.dll", b"fake");
    assert!(dll.is_file());
    let bin = temp.path().join("bin");
    write_fake_dotnet(
        &bin,
        r#"if [ "$1" = build ]; then
  echo "build-line-1"
  sleep 0.05
  echo "build-line-2"
  exit 0
fi
if [ "$1" = exec ]; then
  echo "run-line-1"
  sleep 0.05
  echo "run-line-2"
  exit 0
fi
exit 0"#,
    );
    let _path = PathGuard::prepend(&bin);
    let tools = make_tools(&temp, &workspace, true);
    let ws = workspace_string(&workspace);
    let recorder = EventRecorder::new();
    let app_str = app.to_string_lossy().into_owned();

    let build = tools.start_build(DotnetBuildRequest {
        target_path: app_str.clone(),
        target_name: "App".into(),
        target_kind: DotnetTargetKind::Project,
        configuration: DotnetConfiguration::Debug,
        framework: Some("net9.0".into()),
    });
    let run = tools.start_run(DotnetRunRequest {
        project_path: app_str.clone(),
        configuration: DotnetConfiguration::Debug,
        framework: Some("net9.0".into()),
        profile_name: None,
    });
    assert!(build.started, "{build:?}");
    assert!(run.started, "{run:?}");
    assert_ne!(build.operation_id, run.operation_id);
    recorder.wait_operation_state(
        &ws,
        build.operation_id,
        DotnetOperationState::Succeeded,
        Duration::from_secs(5),
    );
    recorder.wait_operation_state(
        &ws,
        run.operation_id,
        DotnetOperationState::Exited,
        Duration::from_secs(5),
    );

    let build_transcript = tools.get_operation_transcript(build.operation_id).unwrap();
    let run_transcript = tools.get_operation_transcript(run.operation_id).unwrap();
    let build_text: Vec<String> = build_transcript
        .lines
        .iter()
        .map(|line| line.text.clone())
        .collect();
    let run_text: Vec<String> = run_transcript
        .lines
        .iter()
        .map(|line| line.text.clone())
        .collect();
    assert!(build_text.iter().any(|line| line == "build-line-1"), "{build_text:?}");
    assert!(build_text.iter().any(|line| line == "build-line-2"), "{build_text:?}");
    assert!(build_text.iter().all(|line| !line.contains("run-line")), "{build_text:?}");
    assert!(run_text.iter().any(|line| line == "run-line-1"), "{run_text:?}");
    assert!(run_text.iter().any(|line| line == "run-line-2"), "{run_text:?}");
    assert!(run_text.iter().all(|line| !line.contains("build-line")), "{run_text:?}");
    assert!(
        run_text
            .iter()
            .any(|line| line.contains("App · net9.0 · App · Session ")),
        "session header: {run_text:?}"
    );
    assert!(
        run_text
            .iter()
            .any(|line| line.starts_with("Process exited with code 0 after ")),
        "exit line: {run_text:?}"
    );
    assert!(
        run_transcript
            .lines
            .windows(2)
            .all(|pair| pair[0].seq < pair[1].seq),
        "ordered sequences"
    );
    assert_eq!(build_transcript.final_outcome.as_deref(), Some("Build succeeded.  0 warning(s), 0 error(s)."));
    assert!(run_transcript.final_outcome.is_some());
    let run_states = recorder.operation_states(&ws, run.operation_id);
    let running = run_states
        .iter()
        .find(|snapshot| snapshot.state == DotnetOperationState::Running)
        .expect("running event");
    assert!(running.pid.is_some());
    let tag = running.session_tag.clone().expect("session tag");
    assert_eq!(tag.len(), 4);
    assert!(tag.chars().all(|c| c.is_ascii_uppercase() || c.is_ascii_digit()));
    assert_eq!(run_states.last().unwrap().state, DotnetOperationState::Exited);
    assert_eq!(run_states.last().unwrap().exit_code, Some(0));
}

#[test]
fn partial_lines_split_utf8_and_truncation_are_preserved() {
    let temp = TempDir::new("transcript");
    let workspace = temp.child("workspace");
    let app = temp.write("workspace/App/App.csproj", project_xml("Exe", "net9.0"));
    let bin = temp.path().join("bin");
    write_fake_dotnet(
        &bin,
        r#"if [ "$1" = build ]; then
  printf 'caf\303'
  sleep 0.05
  printf '\251 done\n'
  printf 'partial'
  sleep 0.05
  printf ' line\n'
fi
exit 0"#,
    );
    let _path = PathGuard::prepend(&bin);
    let tools = make_tools(&temp, &workspace, true);
    let ws = workspace_string(&workspace);
    let recorder = EventRecorder::new();
    let app_str = app.to_string_lossy().into_owned();

    let build = tools.start_build(DotnetBuildRequest {
        target_path: app_str.clone(),
        target_name: "App".into(),
        target_kind: DotnetTargetKind::Project,
        configuration: DotnetConfiguration::Debug,
        framework: Some("net9.0".into()),
    });
    recorder.wait_operation_state(
        &ws,
        build.operation_id,
        DotnetOperationState::Succeeded,
        Duration::from_secs(5),
    );
    let lines = transcript_lines(&tools, build.operation_id);
    assert!(lines.iter().any(|line| line == "café done"), "{lines:?}");
    assert!(lines.iter().any(|line| line == "partial line"), "{lines:?}");
    assert!(lines.iter().all(|line| !line.contains('\u{FFFD}')), "{lines:?}");
    let output_events = recorder.output_events(&ws, build.operation_id);
    assert!(output_events.iter().any(|line| line == "café done"));

    // >4096 lines truncate with a retained notice across fetches.
    write_fake_dotnet(
        &bin,
        r#"if [ "$1" = build ]; then
  i=1
  while [ "$i" -le 4200 ]; do
    echo "line-$i"
    i=$((i+1))
  done
fi
exit 0"#,
    );
    let big = tools.start_build(DotnetBuildRequest {
        target_path: app_str,
        target_name: "App".into(),
        target_kind: DotnetTargetKind::Project,
        configuration: DotnetConfiguration::Debug,
        framework: Some("net9.0".into()),
    });
    recorder.wait_operation_state(
        &ws,
        big.operation_id,
        DotnetOperationState::Succeeded,
        Duration::from_secs(10),
    );
    let first = tools.get_operation_transcript(big.operation_id).expect("transcript");
    let second = tools.get_operation_transcript(big.operation_id).expect("transcript");
    assert!(first.is_truncated);
    assert!(first.omitted_lines > 0);
    assert_eq!(first.lines.len(), 4096);
    assert!(first.truncation_notice.as_deref().is_some_and(|notice| notice.contains("4,096-line cap")));
    assert_eq!(first.truncation_notice, second.truncation_notice);
    assert_eq!(first.omitted_lines, second.omitted_lines);
    assert_eq!(first.is_truncated, second.is_truncated);
    assert!(first.lines.iter().any(|line| line.text == "line-4200"));
    assert!(first.final_outcome.is_some());
    assert!(recorder.operation_states(&ws, big.operation_id).last().unwrap().state == DotnetOperationState::Succeeded);
}

#[test]
fn run_refuses_libraries_invalid_targets_and_malformed_profiles_without_spawning() {
    let temp = TempDir::new("refuse-run");
    let workspace = temp.child("workspace");
    let library = temp.write("workspace/Lib/Lib.csproj", project_xml("Library", "net9.0"));
    let app = temp.write("workspace/App/App.csproj", project_xml("Exe", "net9.0"));
    temp.write(
        "workspace/App/Properties/launchSettings.json",
        br#"{"profiles":{"Bad":{"commandName":123}}}"#,
    );
    let bin = temp.path().join("bin");
    let marker = temp.path().join("dotnet-ran");
    write_fake_dotnet(
        &bin,
        &format!("echo invoked >> '{}'\nexit 0", marker.display()),
    );
    let _path = PathGuard::prepend(&bin);
    let tools = make_tools(&temp, &workspace, true);
    let recorder = EventRecorder::new();
    let ws = workspace_string(&workspace);

    let library_result = tools.start_run(DotnetRunRequest {
        project_path: library.to_string_lossy().into_owned(),
        configuration: DotnetConfiguration::Debug,
        framework: Some("net9.0".into()),
        profile_name: None,
    });
    assert!(!library_result.started);
    assert_eq!(library_result.operation_id, 0);
    assert!(
        library_result
            .rejection_reason
            .as_deref()
            .is_some_and(|reason| reason.to_lowercase().contains("not runnable")
                || reason.contains("Library")),
        "library rejection: {:?}",
        library_result.rejection_reason
    );
    assert!(library_result.profile_error.is_none());

    let invalid_framework = tools.start_run(DotnetRunRequest {
        project_path: app.to_string_lossy().into_owned(),
        configuration: DotnetConfiguration::Debug,
        framework: Some("net99.0".into()),
        profile_name: None,
    });
    assert!(!invalid_framework.started);
    assert_eq!(invalid_framework.operation_id, 0);
    assert!(
        invalid_framework
            .rejection_reason
            .as_deref()
            .is_some_and(|reason| reason.contains("net99.0"))
    );

    let malformed = tools.start_run(DotnetRunRequest {
        project_path: app.to_string_lossy().into_owned(),
        configuration: DotnetConfiguration::Debug,
        framework: Some("net9.0".into()),
        profile_name: None,
    });
    assert!(!malformed.started);
    assert_eq!(malformed.operation_id, 0);
    let error = malformed.profile_error.expect("profile error");
    assert_eq!(error.profile_name.as_deref(), Some("Bad"));
    assert_eq!(error.field_path, "profiles.Bad.commandName");
    assert_eq!(malformed.rejection_reason.as_deref(), Some(error.message.as_str()));
    assert!(malformed.snapshot.is_none());
    assert!(tools.get_operation_transcript(malformed.operation_id).is_none());
    thread::sleep(Duration::from_millis(100));
    assert!(
        !marker.exists(),
        "refused runs must not launch any process: {:?}",
        recorder.events_for(&ws)
    );
}

#[test]
fn run_starts_after_missing_debugger_resolution() {
    let temp = TempDir::new("run-without-debugger");
    let workspace = temp.child("workspace");
    let app = temp.write("workspace/App/App.csproj", project_xml("Exe", "net9.0"));
    temp.script(
        "workspace/App/run.sh",
        "#!/bin/sh\necho run-without-debugger\n",
    );
    temp.write(
        "workspace/App/Properties/launchSettings.json",
        r#"{"profiles":{"PlainRun":{"commandName":"Executable","executablePath":"./run.sh"}}}"#,
    );
    let _path = PathGuard::lock_only();
    let tools = make_tools(&temp, &workspace, true);
    let recorder = EventRecorder::new();
    let resolution = mink_runtime::debug::resolver::resolve_debugger_in(
        &Default::default(),
        Duration::from_secs(1),
    );
    assert!(!resolution.available);

    let started = tools.start_run(DotnetRunRequest {
        project_path: app.to_string_lossy().into_owned(),
        configuration: DotnetConfiguration::Debug,
        framework: Some("net9.0".into()),
        profile_name: Some("PlainRun".into()),
    });
    assert!(started.started, "{started:?}");
    let terminal = recorder.wait_operation_state(
        &workspace_string(&workspace),
        started.operation_id,
        DotnetOperationState::Exited,
        Duration::from_secs(5),
    );
    assert_eq!(terminal.exit_code, Some(0));
    assert!(
        transcript_lines(&tools, started.operation_id)
            .join("\n")
            .contains("run-without-debugger")
    );
    assert!(tools.debug_list_sessions().is_empty());
}

#[test]
fn run_honors_working_directory_verbatim_args_and_env_while_inspection_masks_secrets() {
    let temp = TempDir::new("run-profile");
    let workspace = temp.child("workspace");
    let app = temp.write("workspace/App/App.csproj", project_xml("Exe", "net9.0"));
    temp.child("workspace/App/sub dir");
    temp.write(
        "workspace/App/dump-env.sh",
        r#"#!/bin/sh
echo "cwd=$(pwd)"
i=0
for arg in "$@"; do
  i=$((i+1))
  echo "arg$i=<$arg>"
done
printf 'marker=%s\n' "$MINK_MARKER"
s="$SUPER_SECRET_API_KEY"
echo "secret_len=${#s}"
echo "url=$ASPNETCORE_URLS"
"#,
    );
    fs::set_permissions(
        temp.path().join("workspace/App/dump-env.sh"),
        fs::Permissions::from_mode(0o755),
    )
    .unwrap();
    temp.write(
        "workspace/App/Properties/launchSettings.json",
        r#"{"profiles":{"Playground":{"commandName":"Executable","executablePath":"./dump-env.sh","commandLineArgs":"\"two words\" \"\" \"with \\\"quote\\\"\"","workingDirectory":"sub dir","applicationUrl":"http://localhost:5123","environmentVariables":{"MINK_MARKER":"visible-value","SUPER_SECRET_API_KEY":"top-secret-value"}}}}"#,
    );
    let _path = PathGuard::lock_only();
    let tools = make_tools(&temp, &workspace, true);
    let recorder = EventRecorder::new();
    let ws = workspace_string(&workspace);
    let app_str = app.to_string_lossy().into_owned();

    let report = tools.inspect_launch_profiles(app_str.clone());
    let profile = report
        .profiles
        .iter()
        .find(|profile| profile.name == "Playground")
        .expect("profile");
    let marker_env = profile
        .environment
        .iter()
        .find(|entry| entry.key == "MINK_MARKER")
        .expect("marker env");
    assert_eq!(marker_env.display_value, "visible-value");
    assert!(!marker_env.is_masked);
    let secret_env = profile
        .environment
        .iter()
        .find(|entry| entry.key == "SUPER_SECRET_API_KEY")
        .expect("secret env");
    assert!(secret_env.is_masked);
    assert!(!secret_env.display_value.contains("top-secret-value"));
    assert_eq!(profile.masked_env_count, 1);
    let debug_report = format!("{report:?}");
    assert!(!debug_report.contains("top-secret-value"), "report leaked secret");

    let started = tools.start_run(DotnetRunRequest {
        project_path: app_str,
        configuration: DotnetConfiguration::Debug,
        framework: Some("net9.0".into()),
        profile_name: Some("Playground".into()),
    });
    assert!(started.started, "{started:?}");
    let snapshot = started.snapshot.clone().expect("snapshot");
    assert_eq!(snapshot.kind, DotnetOperationKind::Run);
    assert_eq!(snapshot.captured_configuration.as_deref(), Some("Debug"));
    assert_eq!(snapshot.captured_framework.as_deref(), Some("net9.0"));
    assert_eq!(snapshot.captured_profile_name.as_deref(), Some("Playground"));
    let tag = snapshot.session_tag.clone().expect("session tag");
    assert_eq!(tag.len(), 4);
    assert_eq!(started.operation_id, snapshot.operation_id);

    let terminal = recorder.wait_operation_state(
        &ws,
        started.operation_id,
        DotnetOperationState::Exited,
        Duration::from_secs(5),
    );
    assert_eq!(terminal.exit_code, Some(0));
    let lines = transcript_lines(&tools, started.operation_id);
    let text = lines.join("\n");
    let expected_cwd = fs::canonicalize(temp.path().join("workspace/App/sub dir")).unwrap();
    assert!(text.contains(&format!("cwd={}", expected_cwd.display())), "{text}");
    assert!(text.contains("arg1=<two words>"), "{text}");
    assert!(text.contains("arg2=<>"), "{text}");
    assert!(text.contains("arg3=<with \"quote\">"), "{text}");
    assert!(text.contains("marker=visible-value"), "{text}");
    assert!(text.contains("secret_len=16"), "{text}");
    assert!(text.contains("url=http://localhost:5123"), "{text}");
    assert!(!text.contains("top-secret-value"), "transcript leaked secret: {text}");
    let events_debug = format!("{:?}", recorder.events_for(&ws));
    assert!(!events_debug.contains("top-secret-value"), "events leaked secret");
    assert!(
        lines.iter().any(|line| line == &format!("App · net9.0 · Playground · Session {tag}")),
        "run header: {lines:?}"
    );
}

#[test]
fn stop_terminates_run_session_and_child_but_leaves_unrelated_process_alive() {
    let temp = TempDir::new("stop-run");
    let workspace = temp.child("workspace");
    let app = temp.write("workspace/App/App.csproj", project_xml("Exe", "net9.0"));
    let app_pid = temp.path().join("app.pid");
    let child_pid = temp.path().join("child.pid");
    let ready = temp.path().join("ready");
    temp.script(
        "workspace/App/app.sh",
        &format!(
            r#"sleep 30 &
child=$!
echo $$ > '{app_pid}'
echo "$child" > '{child_pid}'
echo ready
touch '{ready}'
wait "$child"
exit 0"#,
            app_pid = app_pid.display(),
            child_pid = child_pid.display(),
            ready = ready.display()
        ),
    );
    temp.write(
        "workspace/App/Properties/launchSettings.json",
        r#"{"profiles":{"App":{"commandName":"Executable","executablePath":"./app.sh"}}}"#,
    );
    let _path = PathGuard::lock_only();
    let tools = make_tools(&temp, &workspace, true);
    let recorder = EventRecorder::new();
    let ws = workspace_string(&workspace);

    let mut unrelated = Command::new("sleep")
        .arg("30")
        .stdin(Stdio::null())
        .stdout(Stdio::null())
        .stderr(Stdio::null())
        .spawn()
        .expect("spawn unrelated sleep");
    let unrelated_pid = unrelated.id() as i32;

    let started = tools.start_run(DotnetRunRequest {
        project_path: app.to_string_lossy().into_owned(),
        configuration: DotnetConfiguration::Debug,
        framework: Some("net9.0".into()),
        profile_name: Some("App".into()),
    });
    assert!(started.started, "{started:?}");
    let snapshot = started.snapshot.clone().unwrap();
    let tag = snapshot.session_tag.clone().unwrap();
    assert!(wait_until(Duration::from_secs(3), || read_pid(&app_pid).is_some()
        && read_pid(&child_pid).is_some()
        && ready.exists()));
    let run_pid = read_pid(&app_pid).unwrap();
    let run_child = read_pid(&child_pid).unwrap();
    assert!(pid_alive(run_pid));
    assert!(pid_alive(run_child));

    tools.stop_operation(started.operation_id);
    let terminal = recorder.wait_operation_state(
        &ws,
        started.operation_id,
        DotnetOperationState::Stopped,
        Duration::from_secs(5),
    );
    assert_eq!(terminal.exit_code, None);
    assert!(wait_until(Duration::from_secs(5), || !pid_alive(run_pid)));
    assert!(wait_until(Duration::from_secs(5), || !pid_alive(run_child)));
    assert!(
        pid_alive(unrelated_pid),
        "unrelated process with same executable name must stay alive"
    );
    let lines = transcript_lines(&tools, started.operation_id);
    assert!(
        lines
            .iter()
            .any(|line| line == &format!("Session {tag} stopped by user.")),
        "{lines:?}"
    );
    tools.stop_operation(started.operation_id);
    thread::sleep(Duration::from_millis(80));
    assert_eq!(assert_terminals_once(&recorder, &ws, started.operation_id).len(), 1);

    let _ = unrelated.kill();
    let _ = unrelated.wait();
}

#[test]
fn natural_exit_racing_stop_settles_exactly_once() {
    let temp = TempDir::new("race-stop");
    let workspace = temp.child("workspace");
    let app = temp.write("workspace/App/App.csproj", project_xml("Exe", "net9.0"));
    temp.script("workspace/App/quick.sh", "#!/bin/sh\necho quick\nexit 0\n");
    temp.write(
        "workspace/App/Properties/launchSettings.json",
        r#"{"profiles":{"Quick":{"commandName":"Executable","executablePath":"./quick.sh"}}}"#,
    );
    let _path = PathGuard::lock_only();
    let tools = make_tools(&temp, &workspace, true);
    let recorder = EventRecorder::new();
    let ws = workspace_string(&workspace);
    let app_str = app.to_string_lossy().into_owned();

    for _ in 0..10 {
        let started = tools.start_run(DotnetRunRequest {
            project_path: app_str.clone(),
            configuration: DotnetConfiguration::Debug,
            framework: Some("net9.0".into()),
            profile_name: Some("Quick".into()),
        });
        assert!(started.started);
        tools.stop_operation(started.operation_id);
        recorder.wait_for(Duration::from_secs(5), |events| {
            events.iter().any(|event| {
                matches!(
                    event,
                    Event::DotnetOperationChanged(snapshot)
                        if snapshot.workspace_path == ws
                            && snapshot.operation_id == started.operation_id
                            && (snapshot.state == DotnetOperationState::Exited
                                || snapshot.state == DotnetOperationState::Stopped)
                )
            })
        });
        thread::sleep(Duration::from_millis(35));
        let terminals = assert_terminals_once(&recorder, &ws, started.operation_id);
        assert_eq!(
            terminals.len(),
            1,
            "natural exit and stop must publish one outcome: {terminals:?}"
        );
        assert!(matches!(
            terminals[0].state,
            DotnetOperationState::Exited | DotnetOperationState::Stopped
        ));
    }
}

#[test]
fn missing_executable_launch_failed_transcript_leaves_run_retryable() {
    let temp = TempDir::new("launch-failed");
    let workspace = temp.child("workspace");
    let app = temp.write("workspace/App/App.csproj", project_xml("Exe", "net9.0"));
    let bin = temp.path().join("bin");
    write_fake_dotnet(
        &bin,
        r#"if [ "$1" = exec ]; then
  echo "retry-ok"
fi
exit 0"#,
    );
    let _path = PathGuard::prepend(&bin);
    let tools = make_tools(&temp, &workspace, true);
    let recorder = EventRecorder::new();
    let ws = workspace_string(&workspace);
    let app_str = app.to_string_lossy().into_owned();

    let missing = tools.start_run(DotnetRunRequest {
        project_path: app_str.clone(),
        configuration: DotnetConfiguration::Debug,
        framework: Some("net9.0".into()),
        profile_name: None,
    });
    assert!(!missing.started);
    assert_ne!(missing.operation_id, 0);
    let snapshot = missing.snapshot.expect("launch failed snapshot");
    assert_eq!(snapshot.state, DotnetOperationState::LaunchFailed);
    assert_eq!(snapshot.summary_message, "Launch failed");
    assert!(
        missing
            .rejection_reason
            .as_deref()
            .is_some_and(|reason| reason.contains("Failed to launch 'App'")
                && reason.contains("App.dll")),
        "rejection: {:?}",
        missing.rejection_reason
    );
    let transcript = tools
        .get_operation_transcript(missing.operation_id)
        .expect("launch failed transcript");
    let lines: Vec<String> = transcript.lines.iter().map(|line| line.text.clone()).collect();
    assert_eq!(lines.len(), 4, "{lines:?}");
    assert_eq!(lines[0], "Launching App · net9.0 · App");
    assert!(
        lines[1].starts_with("Failed to launch 'App': executable not found at ")
            && lines[1].ends_with("App.dll."),
        "{lines:?}"
    );
    assert_eq!(lines[2], "Build the project or choose another launch profile, then try again.");
    assert_eq!(lines[3], "No process was started.");
    assert_eq!(transcript.final_outcome.as_deref(), Some("Launch failed"));
    let states = recorder.operation_states(&ws, missing.operation_id);
    assert_eq!(states.len(), 1);
    assert_eq!(states[0].state, DotnetOperationState::LaunchFailed);
    assert!(tools.list_operations().is_empty());

    // Once the executable exists, Run is immediately available again.
    temp.write("workspace/App/bin/Debug/net9.0/App.dll", b"fake");
    let retried = tools.start_run(DotnetRunRequest {
        project_path: app_str,
        configuration: DotnetConfiguration::Debug,
        framework: Some("net9.0".into()),
        profile_name: None,
    });
    assert!(retried.started, "{retried:?}");
    assert_ne!(retried.operation_id, missing.operation_id);
    recorder.wait_operation_state(
        &ws,
        retried.operation_id,
        DotnetOperationState::Exited,
        Duration::from_secs(5),
    );
    let retry_lines = transcript_lines(&tools, retried.operation_id);
    assert!(retry_lines.iter().any(|line| line == "retry-ok"), "{retry_lines:?}");
}

#[test]
fn revoke_stops_active_restore_build_and_run_and_reports_interrupted() {
    let temp = TempDir::new("revoke-runner");
    let workspace = temp.child("workspace");
    let app = temp.write("workspace/App/App.csproj", project_xml("Exe", "net9.0"));
    let _dll = temp.write("workspace/App/bin/Debug/net9.0/App.dll", b"fake");
    let app_pid = temp.path().join("app.pid");
    temp.script(
        "workspace/App/app.sh",
        &format!(
            "#!/bin/sh\necho $$ > '{}'\necho ready\nexec sleep 30\n",
            app_pid.display()
        ),
    );
    temp.write(
        "workspace/App/Properties/launchSettings.json",
        r#"{"profiles":{"App":{"commandName":"Executable","executablePath":"./app.sh"}}}"#,
    );
    let bin = temp.path().join("bin");
    let log = temp.path().join("pids.log");
    write_fake_dotnet(
        &bin,
        &format!(
            r#"if [ "$1" = restore ]; then
  echo $$ >> '{log}'
  echo restoring
  sleep 30
fi
if [ "$1" = build ]; then
  echo $$ >> '{log}'
  echo building
  sleep 30
fi
exit 0"#,
            log = log.display()
        ),
    );
    let _path = PathGuard::prepend(&bin);
    let tools = make_tools(&temp, &workspace, true);
    let recorder = EventRecorder::new();
    let ws = workspace_string(&workspace);
    let app_str = app.to_string_lossy().into_owned();

    let restore = tools.start_restore(DotnetRestoreRequest {
        target_path: app_str.clone(),
        target_name: "App".into(),
        framework: Some("net9.0".into()),
    });
    let build = tools.start_build(DotnetBuildRequest {
        target_path: app_str.clone(),
        target_name: "App".into(),
        target_kind: DotnetTargetKind::Project,
        configuration: DotnetConfiguration::Debug,
        framework: Some("net9.0".into()),
    });
    let run = tools.start_run(DotnetRunRequest {
        project_path: app_str.clone(),
        configuration: DotnetConfiguration::Debug,
        framework: Some("net9.0".into()),
        profile_name: Some("App".into()),
    });
    assert!(restore.started && build.started && run.started);
    assert!(wait_until(Duration::from_secs(3), || {
        let log_text = fs::read_to_string(&log).unwrap_or_default();
        log_text.lines().count() >= 2 && fs::read_to_string(&app_pid).is_ok()
    }));
    let pids = fs::read_to_string(&app_pid).unwrap();
    let run_pid = pids.trim().parse::<i32>().unwrap();
    let restore_pid = fs::read_to_string(&log)
        .unwrap()
        .lines()
        .next()
        .unwrap()
        .parse::<i32>()
        .unwrap();
    assert!(pid_alive(run_pid));

    let revocation = tools.revoke();
    assert!(!tools.is_trusted());
    for expected in ["restore", "build", "run"] {
        assert!(
            revocation.interrupted.iter().any(|action| action == expected),
            "revocation must report {expected}: {:?}",
            revocation.interrupted
        );
    }
    recorder.wait_operation_state(
        &ws,
        restore.operation_id,
        DotnetOperationState::Cancelled,
        Duration::from_secs(5),
    );
    recorder.wait_operation_state(
        &ws,
        build.operation_id,
        DotnetOperationState::Cancelled,
        Duration::from_secs(5),
    );
    recorder.wait_operation_state(
        &ws,
        run.operation_id,
        DotnetOperationState::Stopped,
        Duration::from_secs(5),
    );
    assert!(wait_until(Duration::from_secs(5), || !pid_alive(run_pid)
        && !pid_alive(restore_pid)));
    for id in [restore.operation_id, build.operation_id, run.operation_id] {
        assert_eq!(assert_terminals_once(&recorder, &ws, id).len(), 1);
    }
    let blocked = tools.start_restore(DotnetRestoreRequest {
        target_path: app_str,
        target_name: "App".into(),
        framework: None,
    });
    assert!(!blocked.started);
    assert_eq!(blocked.operation_id, 0);
}

#[test]
fn close_stops_active_sessions_and_suppresses_late_output() {
    let temp = TempDir::new("close-runner");
    let workspace = temp.child("workspace");
    let app = temp.write("workspace/App/App.csproj", project_xml("Exe", "net9.0"));
    let _dll = temp.write("workspace/App/bin/Debug/net9.0/App.dll", b"fake");
    let app_pid = temp.path().join("app.pid");
    temp.script(
        "workspace/App/app.sh",
        &format!(
            "#!/bin/sh\necho $$ > '{}'\necho ready\ni=0\nwhile true; do i=$((i+1)); echo tick-$i; sleep 0.01; done\n",
            app_pid.display()
        ),
    );
    temp.write(
        "workspace/App/Properties/launchSettings.json",
        r#"{"profiles":{"App":{"commandName":"Executable","executablePath":"./app.sh"}}}"#,
    );
    let bin = temp.path().join("bin");
    write_fake_dotnet(
        &bin,
        r#"if [ "$1" = build ]; then
  echo building
  i=0
  while true; do i=$((i+1)); echo build-tick-$i; sleep 0.01; done
fi
exit 0"#,
    );
    let _path = PathGuard::prepend(&bin);
    let tools = make_tools(&temp, &workspace, true);
    let recorder = EventRecorder::new();
    let ws = workspace_string(&workspace);
    let app_str = app.to_string_lossy().into_owned();

    let build = tools.start_build(DotnetBuildRequest {
        target_path: app_str.clone(),
        target_name: "App".into(),
        target_kind: DotnetTargetKind::Project,
        configuration: DotnetConfiguration::Debug,
        framework: Some("net9.0".into()),
    });
    let run = tools.start_run(DotnetRunRequest {
        project_path: app_str,
        configuration: DotnetConfiguration::Debug,
        framework: Some("net9.0".into()),
        profile_name: Some("App".into()),
    });
    assert!(build.started && run.started);
    assert!(wait_until(Duration::from_secs(3), || {
        recorder
            .output_events(&ws, build.operation_id)
            .iter()
            .any(|line| line.starts_with("build-tick-"))
            && read_pid(&app_pid).is_some()
    }));
    let run_pid = read_pid(&app_pid).unwrap();
    assert!(pid_alive(run_pid));

    tools.close();
    let terminal_events = recorder.wait_for(Duration::from_secs(3), |events| {
        events.iter().any(|event| {
            matches!(event, Event::DotnetOperationChanged(snapshot)
                if snapshot.workspace_path == ws && snapshot.operation_id == build.operation_id
                    && snapshot.state == DotnetOperationState::Cancelled)
        }) && events.iter().any(|event| {
            matches!(event, Event::DotnetOperationChanged(snapshot)
                if snapshot.workspace_path == ws && snapshot.operation_id == run.operation_id
                    && snapshot.state == DotnetOperationState::Stopped)
        })
    });
    let event_count = terminal_events.len();
    assert!(wait_until(Duration::from_secs(5), || !pid_alive(run_pid)));
    thread::sleep(Duration::from_millis(250));
    let after = recorder.events();
    assert_eq!(
        after.len(),
        event_count,
        "close must suppress late dotnet output after returning"
    );
    assert_eq!(assert_terminals_once(&recorder, &ws, build.operation_id).len(), 1);
    assert_eq!(assert_terminals_once(&recorder, &ws, run.operation_id).len(), 1);
    assert!(tools.list_operations().is_empty());
}

#[test]
fn real_dotnet_restore_build_diagnostics_clean_rebuild_and_run() {
    let _path = PathGuard::lock_only();
    let temp = TempDir::new("real-dotnet");
    let workspace = temp.child("workspace");
    temp.write(
        "workspace/Harbor.Core/Harbor.Core.csproj",
        project_xml("Library", "net9.0"),
    );
    temp.write(
        "workspace/Harbor.Core/Class1.cs",
        "namespace Harbor.Core; public static class Class1 { public static string Prefix = \"Hello\"; }\n",
    );
    let app = temp.write(
        "workspace/Harbor.App/Harbor.App.csproj",
        project_xml("Exe", "net9.0"),
    );
    temp.write(
        "workspace/Harbor.App/Program.cs",
        r#"using System;

namespace Harbor.App;

public static class Program
{
    public static int Main(string[] args)
    {
        int broken = "temporary error";
        Console.WriteLine("should not build: " + broken);
        return 0;
    }
}
"#,
    );
    let sln = temp.write(
        "workspace/Harbor.sln",
        r#"Microsoft Visual Studio Solution File, Format Version 12.00
# Visual Studio Version 17
Project("{FAE04EC0-301F-11D3-BF4B-00C04F79EFBC}") = "Harbor.App", "Harbor.App\Harbor.App.csproj", "{11111111-1111-1111-1111-111111111111}"
EndProject
Project("{FAE04EC0-301F-11D3-BF4B-00C04F79EFBC}") = "Harbor.Core", "Harbor.Core\Harbor.Core.csproj", "{22222222-2222-2222-2222-222222222222}"
EndProject
Global
	GlobalSection(SolutionConfigurationPlatforms) = preSolution
		Debug|Any CPU = Debug|Any CPU
		Release|Any CPU = Release|Any CPU
	EndGlobalSection
	GlobalSection(ProjectConfigurationPlatforms) = postSolution
		{11111111-1111-1111-1111-111111111111}.Debug|Any CPU.ActiveCfg = Debug|Any CPU
		{11111111-1111-1111-1111-111111111111}.Debug|Any CPU.Build.0 = Debug|Any CPU
		{11111111-1111-1111-1111-111111111111}.Release|Any CPU.ActiveCfg = Release|Any CPU
		{11111111-1111-1111-1111-111111111111}.Release|Any CPU.Build.0 = Release|Any CPU
		{22222222-2222-2222-2222-222222222222}.Debug|Any CPU.ActiveCfg = Debug|Any CPU
		{22222222-2222-2222-2222-222222222222}.Debug|Any CPU.Build.0 = Debug|Any CPU
		{22222222-2222-2222-2222-222222222222}.Release|Any CPU.ActiveCfg = Release|Any CPU
		{22222222-2222-2222-2222-222222222222}.Release|Any CPU.Build.0 = Release|Any CPU
	EndGlobalSection
EndGlobal
"#,
    );
    temp.write(
        "workspace/Harbor.App/Properties/launchSettings.json",
        r#"{"profiles":{"E2E":{"commandName":"Project","commandLineArgs":"\"hello world\" \"\" \"tail\"","environmentVariables":{"MINK_E2E_MARKER":"e2e-visible-marker"}}}}"#,
    );
    let tools = make_tools(&temp, &workspace, true);
    let recorder = EventRecorder::new();
    let ws = workspace_string(&workspace);
    let app_str = app.to_string_lossy().into_owned();

    let targets = tools.discover_targets();
    assert!(
        targets
            .targets
            .iter()
            .any(|target| target.path == sln.to_string_lossy().replace('\\', "/")
                && target.kind == DotnetTargetKind::Solution),
        "solution discovered: {targets:?}"
    );

    // Explicit restore of the solution succeeds without building binaries.
    let restore = tools.start_restore(DotnetRestoreRequest {
        target_path: sln.to_string_lossy().into_owned(),
        target_name: "Harbor.sln".into(),
        framework: None,
    });
    assert!(restore.started, "{restore:?}");
    recorder.wait_operation_state(
        &ws,
        restore.operation_id,
        DotnetOperationState::Succeeded,
        Duration::from_secs(120),
    );
    assert!(
        !workspace.join("Harbor.App/bin/Debug/net9.0/Harbor.App.dll").exists(),
        "restore must never trigger a build"
    );

    // Broken project produces a parsed structured error and a failed terminal state.
    let broken = tools.start_build(DotnetBuildRequest {
        target_path: app_str.clone(),
        target_name: "Harbor.App".into(),
        target_kind: DotnetTargetKind::Project,
        configuration: DotnetConfiguration::Debug,
        framework: Some("net9.0".into()),
    });
    assert!(broken.started, "{broken:?}");
    let broken_terminal = recorder.wait_operation_state(
        &ws,
        broken.operation_id,
        DotnetOperationState::Failed,
        Duration::from_secs(120),
    );
    assert!(broken_terminal.error_count >= 1, "{broken_terminal:?}");
    let broken_problems = recorder.build_problem_events(&ws, broken.operation_id);
    let broken_final = broken_problems.last().expect("broken final problems");
    assert!(broken_final.is_final);
    assert!(
        broken_final
            .diagnostics
            .iter()
            .any(|diagnostic| diagnostic.code == "CS0029"
                && diagnostic.severity == "error"
                && diagnostic.project_name == "Harbor.App"
                && diagnostic.framework.as_deref() == Some("net9.0")
                && diagnostic.target_display == "Harbor.App · net9.0"),
        "parsed diagnostics: {:?}",
        broken_final.diagnostics
    );

    // Fix the source, then a clean rebuild clears the previous diagnostic rows.
    temp.write(
        "workspace/Harbor.App/Program.cs",
        r#"using System;

namespace Harbor.App;

public static class Program
{
    public static int Main(string[] args)
    {
        Console.WriteLine("cwd=" + Environment.CurrentDirectory);
        Console.WriteLine("args=" + string.Join("|", args));
        Console.WriteLine("marker=" + Environment.GetEnvironmentVariable("MINK_E2E_MARKER"));
        return 0;
    }
}
"#,
    );
    let clean = tools.start_build(DotnetBuildRequest {
        target_path: app_str.clone(),
        target_name: "Harbor.App".into(),
        target_kind: DotnetTargetKind::Project,
        configuration: DotnetConfiguration::Debug,
        framework: Some("net9.0".into()),
    });
    let clean_terminal = recorder.wait_operation_state(
        &ws,
        clean.operation_id,
        DotnetOperationState::Succeeded,
        Duration::from_secs(120),
    );
    assert_eq!(clean_terminal.error_count, 0);
    let clean_final = recorder
        .build_problem_events(&ws, clean.operation_id)
        .pop()
        .expect("clean final problems");
    assert!(clean_final.is_final);
    assert!(clean_final.cleared_previous_count >= 1, "{clean_final:?}");
    assert!(clean_final.diagnostics.is_empty(), "{clean_final:?}");

    // Run the built console app with space-containing and empty args plus env.
    let run = tools.start_run(DotnetRunRequest {
        project_path: app_str,
        configuration: DotnetConfiguration::Debug,
        framework: Some("net9.0".into()),
        profile_name: Some("E2E".into()),
    });
    assert!(run.started, "{run:?}");
    let run_terminal = recorder.wait_operation_state(
        &ws,
        run.operation_id,
        DotnetOperationState::Exited,
        Duration::from_secs(60),
    );
    assert_eq!(run_terminal.exit_code, Some(0));
    let run_text = transcript_lines(&tools, run.operation_id).join("\n");
    assert!(run_text.contains("args=hello world||tail"), "{run_text}");
    assert!(run_text.contains("marker=e2e-visible-marker"), "{run_text}");
    assert!(
        run_text.contains(&format!("cwd={}", fs::canonicalize(workspace.join("Harbor.App")).unwrap().display())),
        "{run_text}"
    );
}

// Keep unused import warning-free for the shared request type alias.
#[allow(dead_code)]
fn _type_check(result: DotnetOperationStartResult) -> DotnetOperationStartResult {
    result
}

#[test]
fn start_run_resolves_artifacts_output_executable() {
    let temp = TempDir::new("artifacts-run");
    let workspace = temp.child("workspace");
    temp.write(
        "workspace/Directory.Build.props",
        r#"<Project><PropertyGroup><UseArtifactsOutput>true</UseArtifactsOutput></PropertyGroup></Project>"#,
    );
    let app = temp.write(
        "workspace/src/Basket.API/Basket.API.csproj",
        project_xml("Exe", "net11.0"),
    );
    let artifact_dll = temp.write(
        "workspace/artifacts/bin/Basket.API/debug/Basket.API.dll",
        b"fake-dll",
    );
    let bin = temp.path().join("bin");
    write_fake_dotnet(&bin, "echo \"exec_args=$*\"\nexit 0");
    let _path = PathGuard::prepend(&bin);
    let tools = make_tools(&temp, &workspace, true);
    let recorder = EventRecorder::new();
    let ws = workspace_string(&workspace);

    let run = tools.start_run(DotnetRunRequest {
        project_path: app.to_string_lossy().into_owned(),
        configuration: DotnetConfiguration::Debug,
        framework: Some("net11.0".into()),
        profile_name: None,
    });
    assert!(run.started, "artifacts run should start: {run:?}");
    let terminal = recorder.wait_operation_state(
        &ws,
        run.operation_id,
        DotnetOperationState::Exited,
        Duration::from_secs(5),
    );
    assert_eq!(terminal.exit_code, Some(0));
    let output = transcript_lines(&tools, run.operation_id).join("\n");
    assert!(
        output.contains(&format!("exec {}", artifact_dll.to_string_lossy())),
        "expected artifacts dll invocation, got: {output}"
    );

    // Multi-TFM pivot (<config_lower>_<tfm>).
    fs::remove_file(&artifact_dll).unwrap();
    let tfm_dll = temp.write(
        "workspace/artifacts/bin/Basket.API/release_net11.0/Basket.API.dll",
        b"fake-dll",
    );
    let run_release = tools.start_run(DotnetRunRequest {
        project_path: app.to_string_lossy().into_owned(),
        configuration: DotnetConfiguration::Release,
        framework: Some("net11.0".into()),
        profile_name: None,
    });
    assert!(run_release.started, "artifacts release run should start: {run_release:?}");
    let terminal_release = recorder.wait_operation_state(
        &ws,
        run_release.operation_id,
        DotnetOperationState::Exited,
        Duration::from_secs(5),
    );
    assert_eq!(terminal_release.exit_code, Some(0));
    let release_output = transcript_lines(&tools, run_release.operation_id).join("\n");
    assert!(
        release_output.contains(&format!("exec {}", tfm_dll.to_string_lossy())),
        "expected multi-tfm artifacts dll invocation, got: {release_output}"
    );
}

#[test]
fn start_run_resolves_inherited_tfm_nested_rid_and_artifacts_without_framework() {
    let temp = TempDir::new("fallback-run");
    let workspace = temp.child("workspace");
    let bin = temp.path().join("bin");
    write_fake_dotnet(&bin, "echo \"exec_args=$*\"\nexit 0");
    let _path = PathGuard::prepend(&bin);
    let tools = make_tools(&temp, &workspace, true);
    let recorder = EventRecorder::new();
    let ws = workspace_string(&workspace);

    // 1. TargetFramework inherited from Directory.Build.props.
    temp.write(
        "workspace/Directory.Build.props",
        r#"<Project><PropertyGroup><TargetFramework>net9.0</TargetFramework></PropertyGroup></Project>"#,
    );
    let inherited = temp.write(
        "workspace/src/Inherited.Api/Inherited.Api.csproj",
        r#"<Project Sdk="Microsoft.NET.Sdk.Web"></Project>"#,
    );
    let inherited_dll = temp.write(
        "workspace/src/Inherited.Api/bin/Debug/net9.0/Inherited.Api.dll",
        b"fake-dll",
    );
    let r1 = tools.start_run(DotnetRunRequest {
        project_path: inherited.to_string_lossy().into_owned(),
        configuration: DotnetConfiguration::Debug,
        framework: None,
        profile_name: None,
    });
    assert!(r1.started, "inherited TFM run should start: {r1:?}");
    let t1 = recorder.wait_operation_state(&ws, r1.operation_id, DotnetOperationState::Exited, Duration::from_secs(5));
    assert_eq!(t1.exit_code, Some(0));
    assert!(transcript_lines(&tools, r1.operation_id).join("\n").contains(&format!("exec {}", inherited_dll.to_string_lossy())));

    // 2. Fallback scan finds <out_dir>/<tfm>/<rid>/<AssemblyName>.dll (ignoring ref/ and refint/).
    let rid_app = temp.write(
        "workspace/src/Rid.Api/Rid.Api.csproj",
        r#"<Project Sdk="Microsoft.NET.Sdk.Web"><PropertyGroup><TargetFramework>net9.0</TargetFramework></PropertyGroup></Project>"#,
    );
    let _ref_dll = temp.write("workspace/src/Rid.Api/bin/Debug/net9.0/ref/Rid.Api.dll", b"ref");
    let _refint_dll = temp.write("workspace/src/Rid.Api/bin/Debug/net9.0/refint/Rid.Api.dll", b"refint");
    let rid_dll = temp.write(
        "workspace/src/Rid.Api/bin/Debug/net9.0/osx-arm64/Rid.Api.dll",
        b"real-rid-dll",
    );
    let r2 = tools.start_run(DotnetRunRequest {
        project_path: rid_app.to_string_lossy().into_owned(),
        configuration: DotnetConfiguration::Debug,
        framework: Some("net9.0".into()),
        profile_name: None,
    });
    assert!(r2.started, "RID nested run should start: {r2:?}");
    let t2 = recorder.wait_operation_state(&ws, r2.operation_id, DotnetOperationState::Exited, Duration::from_secs(5));
    assert_eq!(t2.exit_code, Some(0));
    let out2 = transcript_lines(&tools, r2.operation_id).join("\n");
    assert!(out2.contains(&format!("exec {}", rid_dll.to_string_lossy())), "got: {out2}");
    assert!(!out2.contains("/ref/"));
    assert!(!out2.contains("/refint/"));

    // 3. Fallback scan finds <out_dir>/<tfm>/<AssemblyName>.dll even when framework is None.
    let no_fw_app = temp.write(
        "workspace/src/NoFw.Api/NoFw.Api.csproj",
        r#"<Project Sdk="Microsoft.NET.Sdk.Web"><PropertyGroup><OutputType>Exe</OutputType></PropertyGroup></Project>"#,
    );
    let no_fw_dll = temp.write(
        "workspace/src/NoFw.Api/bin/Debug/net10.0/NoFw.Api.dll",
        b"nofw-dll",
    );
    // Remove Directory.Build.props temporarily so framework stays None during discovery.
    fs::remove_file(workspace.join("Directory.Build.props")).unwrap();
    let r3 = tools.start_run(DotnetRunRequest {
        project_path: no_fw_app.to_string_lossy().into_owned(),
        configuration: DotnetConfiguration::Debug,
        framework: None,
        profile_name: None,
    });
    assert!(r3.started, "framework-less subdir scan run should start: {r3:?}");
    let t3 = recorder.wait_operation_state(&ws, r3.operation_id, DotnetOperationState::Exited, Duration::from_secs(5));
    assert_eq!(t3.exit_code, Some(0));
    assert!(transcript_lines(&tools, r3.operation_id).join("\n").contains(&format!("exec {}", no_fw_dll.to_string_lossy())));

    // 4. Artifacts pivot scan finds <artifacts_root>/bin/<Project>/<config_lower>_<tfm>/<AssemblyName>.dll when framework is None.
    temp.write(
        "workspace/Directory.Build.props",
        r#"<Project><PropertyGroup><UseArtifactsOutput>true</UseArtifactsOutput></PropertyGroup></Project>"#,
    );
    let art_app = temp.write(
        "workspace/src/ArtNoFw.Api/ArtNoFw.Api.csproj",
        r#"<Project Sdk="Microsoft.NET.Sdk.Web"><PropertyGroup><OutputType>Exe</OutputType></PropertyGroup></Project>"#,
    );
    let art_dll = temp.write(
        "workspace/artifacts/bin/ArtNoFw.Api/debug_net11.0/ArtNoFw.Api.dll",
        b"art-dll",
    );
    let r4 = tools.start_run(DotnetRunRequest {
        project_path: art_app.to_string_lossy().into_owned(),
        configuration: DotnetConfiguration::Debug,
        framework: None,
        profile_name: None,
    });
    assert!(r4.started, "artifacts pivot scan run should start: {r4:?}");
    let t4 = recorder.wait_operation_state(&ws, r4.operation_id, DotnetOperationState::Exited, Duration::from_secs(5));
    assert_eq!(t4.exit_code, Some(0));
    assert!(transcript_lines(&tools, r4.operation_id).join("\n").contains(&format!("exec {}", art_dll.to_string_lossy())));
}
