use std::fs;
use std::io::{BufRead, BufReader, Read, Write};
use std::os::unix::fs::FileTypeExt;
use std::os::unix::net::UnixStream;
use std::path::{Path, PathBuf};
use std::process::{Child, Command, Stdio};
use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};
use std::sync::{Arc, mpsc};
use std::thread;
use std::time::{Duration, Instant};

use serde_json::{Value, json};

use mink_runtime::debug::hot_reload::{HotReloadSession, HotReloadSourceFile};
use mink_runtime::debug::hot_reload_project::load_project_modules;
use mink_runtime::debug::model::{HotReloadApplyOutcome, HotReloadModuleStatus};

static NEXT_TEMP: AtomicU64 = AtomicU64::new(0);

struct TempDir {
    path: PathBuf,
}

impl TempDir {
    fn new(label: &str) -> Self {
        let id = NEXT_TEMP.fetch_add(1, Ordering::Relaxed);
        let path = std::env::temp_dir().join(format!(
            "mink-hot-reload-test-{label}-{}-{id}",
            std::process::id()
        ));
        fs::create_dir_all(&path).expect("create temp dir");
        Self { path }
    }

    fn path(&self) -> &Path {
        &self.path
    }
}

impl Drop for TempDir {
    fn drop(&mut self) {
        let _ = fs::remove_dir_all(&self.path);
    }
}

fn bundled_hot_reload_dir() -> Option<PathBuf> {
    let root = Path::new(env!("CARGO_MANIFEST_DIR")).join("../../..");
    let dir = root.join("src/desktop/features/Resources/hot-reload");
    for dll in ["MinkHotReloadHook.dll", "MinkHotReloadDelta.dll"] {
        if !dir.join(dll).is_file() {
            eprintln!(
                "skipping Hot Reload test: bundled {dll} is not provisioned at {}; run `just hot-reload`",
                dir.display()
            );
            return None;
        }
    }
    Some(dir)
}

const BASELINE_PROGRAM: &str = r#"using System;
using System.Threading;
class Program {
    static string Message() { return "V1"; }
    static void Main() {
        Console.WriteLine("START:" + Message());
        Console.Out.Flush();
        for (int i = 0; i < 1000; i++) {
            Console.WriteLine("TICK:" + Message());
            Console.Out.Flush();
            Thread.Sleep(50);
        }
    }
}
"#;

fn build_debug_app(temp: &TempDir) -> (PathBuf, PathBuf) {
    fs::write(
        temp.path().join("App.csproj"),
        r#"<Project Sdk="Microsoft.NET.Sdk">
  <PropertyGroup>
    <OutputType>Exe</OutputType>
    <TargetFramework>net9.0</TargetFramework>
    <Nullable>disable</Nullable>
    <ImplicitUsings>enable</ImplicitUsings>
  </PropertyGroup>
</Project>
"#,
    )
    .unwrap();
    fs::write(
        temp.path().join("NuGet.config"),
        "<configuration><packageSources><clear /></packageSources></configuration>",
    )
    .unwrap();
    let program_path = temp.path().join("Program.cs");
    fs::write(&program_path, BASELINE_PROGRAM).unwrap();
    let build = Command::new("dotnet")
        .args([
            "build",
            "-c",
            "Debug",
            "--nologo",
            "-v:q",
            "-p:RestoreIgnoreFailedSources=true",
        ])
        .current_dir(temp.path())
        .env("DOTNET_CLI_TELEMETRY_OPTOUT", "1")
        .env("DOTNET_NOLOGO", "1")
        .env("DOTNET_SKIP_FIRST_TIME_EXPERIENCE", "1")
        .output()
        .expect("run dotnet build");
    assert!(
        build.status.success(),
        "dotnet build failed:\nstdout:\n{}\nstderr:\n{}",
        String::from_utf8_lossy(&build.stdout),
        String::from_utf8_lossy(&build.stderr)
    );
    let app_dll = temp.path().join("bin/Debug/net9.0/App.dll");
    assert!(app_dll.is_file(), "missing {}", app_dll.display());
    (program_path, app_dll)
}

struct ChildGuard {
    child: Child,
    stdout_rx: mpsc::Receiver<String>,
    stderr_buffer: std::sync::Arc<std::sync::Mutex<String>>,
}

impl ChildGuard {
    fn spawn(app_dll: &Path, env: &[mink_runtime::debug::model::DebugEnvVar]) -> Self {
        let mut command = Command::new("dotnet");
        command
            .arg(app_dll)
            .stdin(Stdio::null())
            .stdout(Stdio::piped())
            .stderr(Stdio::piped());
        for variable in env {
            command.env(&variable.key, &variable.value);
        }
        let mut child = command.spawn().expect("spawn hot reload target");
        let stdout = child.stdout.take().expect("piped stdout");
        let stderr = child.stderr.take().expect("piped stderr");
        let (tx, rx) = mpsc::channel();
        thread::spawn(move || {
            let reader = BufReader::new(stdout);
            for line in reader.lines().map_while(Result::ok) {
                if tx.send(line).is_err() {
                    break;
                }
            }
        });
        let stderr_buffer = std::sync::Arc::new(std::sync::Mutex::new(String::new()));
        let stderr_clone = std::sync::Arc::clone(&stderr_buffer);
        thread::spawn(move || {
            let mut text = String::new();
            let mut reader = BufReader::new(stderr);
            let _ = reader.read_to_string(&mut text);
            *stderr_clone.lock().unwrap() = text;
        });
        Self {
            child,
            stdout_rx: rx,
            stderr_buffer,
        }
    }

    fn pid(&self) -> u32 {
        self.child.id()
    }

    fn is_alive(&mut self) -> bool {
        self.child
            .try_wait()
            .ok()
            .flatten()
            .is_none()
    }

    fn wait_for_line(&mut self, needle: &str, timeout: Duration) -> bool {
        let deadline = Instant::now() + timeout;
        while Instant::now() < deadline {
            let remaining = deadline.saturating_duration_since(Instant::now());
            match self.stdout_rx.recv_timeout(remaining.min(Duration::from_millis(250))) {
                Ok(line) => {
                    if line.contains(needle) {
                        return true;
                    }
                }
                Err(mpsc::RecvTimeoutError::Timeout) => {}
                Err(mpsc::RecvTimeoutError::Disconnected) => return false,
            }
        }
        false
    }

    fn drain_until_line(&mut self, needle: &str, timeout: Duration) -> bool {
        self.wait_for_line(needle, timeout)
    }

    fn stderr_text(&self) -> String {
        self.stderr_buffer.lock().unwrap().clone()
    }
}

impl Drop for ChildGuard {
    fn drop(&mut self) {
        let _ = self.child.kill();
        let _ = self.child.wait();
    }
}

#[test]
fn prepare_launch_environment_binds_socket_and_unknown_session_fails_honestly() {
    let Some(hot_reload_dir) = bundled_hot_reload_dir() else {
        return;
    };
    let temp = TempDir::new("env");
    let session = HotReloadSession::new();
    let baseline_assembly = temp.path().join("App.dll");
    let env = session
        .prepare_launch_environment(
            1,
            &hot_reload_dir,
            &baseline_assembly,
            vec![HotReloadSourceFile::new(
                temp.path().join("Program.cs").to_string_lossy(),
                "class Program { static void Main() {} }",
            )],
        )
        .expect("prepare launch environment");
    assert_eq!(env.len(), 3);
    let modifiable = env
        .iter()
        .find(|variable| variable.key == "DOTNET_MODIFIABLE_ASSEMBLIES")
        .expect("DOTNET_MODIFIABLE_ASSEMBLIES");
    assert_eq!(modifiable.value, "debug");
    let startup_hooks = env
        .iter()
        .find(|variable| variable.key == "DOTNET_STARTUP_HOOKS")
        .expect("DOTNET_STARTUP_HOOKS");
    assert!(startup_hooks.value.ends_with("MinkHotReloadHook.dll"));
    let socket_var = env
        .iter()
        .find(|variable| variable.key == "MINK_HOT_RELOAD_SOCKET")
        .expect("MINK_HOT_RELOAD_SOCKET");
    let socket_path = PathBuf::from(&socket_var.value);
    let metadata = fs::metadata(&socket_path).expect("socket file exists");
    assert!(metadata.file_type().is_socket());
    assert!(socket_path
        .file_name()
        .and_then(|name| name.to_str())
        .is_some_and(|name| name.starts_with("mink-hr-") && name.ends_with(".sock")));

    // Attached / unprepared sessions must never report a false success.
    let missing = session.apply_code_changes(
        999,
        vec![HotReloadSourceFile::new("Program.cs", "class Program {}")],
        None,
    );
    assert!(!missing.applied);
    assert!(missing.requires_rebuild_and_restart);
    assert!(!missing.summary.is_empty());
    assert!(missing.error_message.is_some());
    assert!(missing.rude_edits.is_empty());
    assert_eq!(missing.applied_file_count, 0);

    // Missing helper directory is rejected.
    let missing_dir = temp.path().join("missing-tools");
    let error = session
        .prepare_launch_environment(2, &missing_dir, &baseline_assembly, Vec::new())
        .expect_err("missing hot reload helper directory must fail");
    assert!(error.contains("MinkHotReloadHook.dll"));

    session.cleanup_session(1);
    assert!(!socket_path.exists(), "cleanup should unlink the socket");
}

#[test]
fn live_dotnet_hot_reload_applies_method_body_and_rejects_rude_edits() {
    let Some(hot_reload_dir) = bundled_hot_reload_dir() else {
        return;
    };
    let temp = TempDir::new("live");
    let (program_path, app_dll) = build_debug_app(&temp);
    let program_path_string = program_path.to_string_lossy().into_owned();
    let baseline_text = fs::read_to_string(&program_path).unwrap();
    let session = HotReloadSession::new();
    let env = session
        .prepare_launch_environment(
            42,
            &hot_reload_dir,
            &app_dll,
            vec![HotReloadSourceFile::new(
                program_path_string.clone(),
                baseline_text.clone(),
            )],
        )
        .expect("prepare hot reload environment");
    let socket_path = PathBuf::from(
        env.iter()
            .find(|variable| variable.key == "MINK_HOT_RELOAD_SOCKET")
            .unwrap()
            .value
            .clone(),
    );

    let mut child = ChildGuard::spawn(&app_dll, &env);
    let original_pid = child.pid();
    assert!(
        child.wait_for_line("START:V1", Duration::from_secs(10)),
        "target app did not start; stderr: {}",
        child.stderr_text()
    );

    // Supported method-body edit: V1 -> V2 while the process keeps running.
    let updated_text = baseline_text.replace("return \"V1\";", "return \"V2\";");
    assert_ne!(updated_text, baseline_text);
    let applied = session.apply_code_changes(
        42,
        vec![HotReloadSourceFile::new(
            program_path_string.clone(),
            updated_text.clone(),
        )],
        None,
    );
    assert!(
        applied.applied,
        "supported build should apply: summary={} error={:?} rude={:?} stderr={}",
        applied.summary,
        applied.error_message,
        applied.rude_edits,
        child.stderr_text()
    );
    assert!(!applied.requires_rebuild_and_restart);
    assert_eq!(applied.applied_file_count, 1);
    assert!(applied.rude_edits.is_empty());
    assert!(applied.error_message.is_none());
    assert!(child.drain_until_line("TICK:V2", Duration::from_secs(5)));
    assert_eq!(child.pid(), original_pid, "PID must stay the same");
    assert!(child.is_alive(), "process must stay alive after hot reload");

    // Rude edit: adding a field is rejected with structured rude edits.
    let rude_text = updated_text.replace(
        "class Program {",
        "class Program {\n    static int ExtraField = 1;",
    );
    assert_ne!(rude_text, updated_text);
    let rejected = session.apply_code_changes(
        42,
        vec![HotReloadSourceFile::new(
            program_path_string.clone(),
            rude_text,
        )],
        None,
    );
    assert!(!rejected.applied);
    assert!(rejected.requires_rebuild_and_restart);
    assert!(!rejected.rude_edits.is_empty(), "expected structured rude edits");
    assert!(rejected
        .rude_edits
        .iter()
        .any(|edit| edit.code.starts_with("ENC") && !edit.message.is_empty()));
    assert!(rejected.summary.to_lowercase().contains("rebuild"));
    assert_eq!(rejected.applied_file_count, 0);
    // The live process remains healthy and keeps running the applied V2 body.
    assert!(child.drain_until_line("TICK:V2", Duration::from_secs(3)));
    assert!(child.is_alive());
    assert_eq!(child.pid(), original_pid);

    // Baseline was not corrupted by the rejected edit: re-sending V2 reports no changes.
    let no_changes = session.apply_code_changes(
        42,
        vec![HotReloadSourceFile::new(
            program_path_string.clone(),
            updated_text,
        )],
        None,
    );
    assert!(!no_changes.applied);
    assert!(!no_changes.requires_rebuild_and_restart);
    assert!(no_changes.rude_edits.is_empty());
    assert!(no_changes.error_message.is_none());
    assert!(child.is_alive());
    assert_eq!(child.pid(), original_pid);

    // Files on disk were never modified by the manager/hook.
    assert_eq!(fs::read_to_string(&program_path).unwrap(), baseline_text);

    session.cleanup_session(42);
    assert!(!socket_path.exists());
    assert!(child.is_alive(), "cleanup must not kill the target process");
    drop(child);

    // Launching the hook without DOTNET_MODIFIABLE_ASSEMBLIES=debug reports
    // is_supported == false and must never falsely claim to apply changes.
    let env = session
        .prepare_launch_environment(
            43,
            &hot_reload_dir,
            &app_dll,
            vec![HotReloadSourceFile::new(
                program_path_string.clone(),
                baseline_text.clone(),
            )],
        )
        .expect("prepare unsupported runtime environment");
    let unsupported_env: Vec<_> = env
        .into_iter()
        .filter(|variable| variable.key != "DOTNET_MODIFIABLE_ASSEMBLIES")
        .collect();
    let mut unsupported_child = ChildGuard::spawn(&app_dll, &unsupported_env);
    assert!(
        unsupported_child.wait_for_line("START:V1", Duration::from_secs(10)),
        "unsupported target did not start; stderr: {}",
        unsupported_child.stderr_text()
    );
    let unsupported = session.apply_code_changes(
        43,
        vec![HotReloadSourceFile::new(
            program_path_string.clone(),
            baseline_text.replace("return \"V1\";", "return \"V3\";"),
        )],
        None,
    );
    assert!(!unsupported.applied);
    assert!(unsupported.requires_rebuild_and_restart);
    assert!(
        unsupported
            .error_message
            .as_deref()
            .is_some_and(|message| message.contains("MetadataUpdater")
                || message.contains("DOTNET_MODIFIABLE_ASSEMBLIES")),
        "unexpected unsupported error: {:?}",
        unsupported.error_message
    );
    assert!(unsupported_child.wait_for_line("TICK:V1", Duration::from_secs(3)));
    assert!(unsupported_child.is_alive());
    session.cleanup_session(43);
}
fn spawn_fake_hook(
    socket_path: PathBuf,
    apply_seen: mpsc::Sender<()>,
    release_apply: mpsc::Receiver<()>,
    acknowledge: bool,
) -> thread::JoinHandle<usize> {
    thread::spawn(move || {
        let mut stream = loop {
            match UnixStream::connect(&socket_path) {
                Ok(stream) => break stream,
                Err(_) => thread::sleep(Duration::from_millis(10)),
            }
        };
        let reader_stream = stream.try_clone().expect("clone hook stream");
        let mut reader = BufReader::new(reader_stream);
        let mut apply_count = 0usize;
        loop {
            let mut line = String::new();
            match reader.read_line(&mut line) {
                Ok(0) | Err(_) => break,
                Ok(_) => {}
            }
            let trimmed = line.trim();
            if trimmed.is_empty() {
                continue;
            }
            let request: Value = serde_json::from_str(trimmed).expect("fake hook request JSON");
            let id = request.get("id").cloned().unwrap_or(Value::Null);
            let command = request
                .get("command")
                .and_then(Value::as_str)
                .unwrap_or("apply");
            let response = if command == "capabilities" {
                json!({
                    "id": id,
                    "ok": true,
                    "is_supported": true,
                    "assemblies": [],
                })
            } else {
                apply_count += 1;
                let _ = apply_seen.send(());
                let _ = release_apply.recv();
                if !acknowledge {
                    break;
                }
                json!({"id": id, "ok": true})
            };
            let mut text = serde_json::to_string(&response).expect("fake hook response JSON");
            text.push('\n');
            if stream
                .write_all(text.as_bytes())
                .and_then(|_| stream.flush())
                .is_err()
            {
                break;
            }
        }
        apply_count
    })
}

#[test]
fn hot_reload_requires_running_and_does_not_queue_during_pause() {
    let temp = TempDir::new("running-gate");
    let (program_path, app_dll) = build_debug_app(&temp);
    let program_path_string = program_path.to_string_lossy().into_owned();
    let baseline_text = fs::read_to_string(&program_path).unwrap();
    let updated_v2 = baseline_text.replace("return \"V1\";", "return \"V2\";");
    let updated_v3 = baseline_text.replace("return \"V1\";", "return \"V3\";");
    let Some(hot_reload_dir) = bundled_hot_reload_dir() else {
        return;
    };
    let session = HotReloadSession::new();

    // No hook/process is connected for session 50: a non-running check must
    // return before any hook IO instead of waiting for the 3s ready timeout.
    let _ = session
        .prepare_launch_environment(
            50,
            &hot_reload_dir,
            &app_dll,
            vec![HotReloadSourceFile::new(
                program_path_string.clone(),
                baseline_text.clone(),
            )],
        )
        .expect("prepare non-running session");
    let started = Instant::now();
    let blocked = session.apply_code_changes_checked(
        50,
        vec![HotReloadSourceFile::new(
            program_path_string.clone(),
            updated_v2.clone(),
        )],
        None,
        &|| false,
    );
    assert!(
        started.elapsed() < Duration::from_millis(100),
        "non-running gate waited for hook IO: {:?}",
        started.elapsed()
    );
    assert_eq!(blocked.outcome, HotReloadApplyOutcome::RunningRequired);
    assert!(!blocked.applied);
    assert_eq!(blocked.applied_file_count, 0);
    assert!(!blocked.requires_rebuild_and_restart);
    assert!(blocked.error_message.is_none());
    assert!(blocked.summary.contains("resume"));
    assert!(blocked
        .summary
        .to_lowercase()
        .contains("no update was applied or queued"));
    session.cleanup_session(50);

    // Live child: repeated paused saves refuse quickly and never queue/replay.
    let env = session
        .prepare_launch_environment(
            51,
            &hot_reload_dir,
            &app_dll,
            vec![HotReloadSourceFile::new(
                program_path_string.clone(),
                baseline_text.clone(),
            )],
        )
        .expect("prepare paused-save session");
    let socket_path = PathBuf::from(
        env.iter()
            .find(|variable| variable.key == "MINK_HOT_RELOAD_SOCKET")
            .expect("socket env")
            .value
            .clone(),
    );
    let mut child = ChildGuard::spawn(&app_dll, &env);
    assert!(
        child.wait_for_line("START:V1", Duration::from_secs(10)),
        "target app did not start; stderr: {}",
        child.stderr_text()
    );
    for _ in 0..3 {
        let started = Instant::now();
        let paused = session.apply_code_changes_checked(
            51,
            vec![HotReloadSourceFile::new(
                program_path_string.clone(),
                updated_v2.clone(),
            )],
            None,
            &|| false,
        );
        assert!(
            started.elapsed() < Duration::from_millis(100),
            "repeated paused save waited for hook IO: {:?}",
            started.elapsed()
        );
        assert_eq!(paused.outcome, HotReloadApplyOutcome::RunningRequired);
        assert!(!paused.applied);
        assert!(!paused.requires_rebuild_and_restart);
    }
    assert!(child.drain_until_line("TICK:V1", Duration::from_secs(3)));

    // Explicit retry after resume applies; edits were preserved, not replayed.
    let applied = session.apply_code_changes_checked(
        51,
        vec![HotReloadSourceFile::new(
            program_path_string.clone(),
            updated_v2.clone(),
        )],
        None,
        &|| true,
    );
    assert_eq!(applied.outcome, HotReloadApplyOutcome::Applied);
    assert!(applied.applied);
    assert!(child.drain_until_line("TICK:V2", Duration::from_secs(5)));

    // Re-pause refuses V3 and leaves V2 active.
    let paused_again = session.apply_code_changes_checked(
        51,
        vec![HotReloadSourceFile::new(
            program_path_string.clone(),
            updated_v3.clone(),
        )],
        None,
        &|| false,
    );
    assert_eq!(paused_again.outcome, HotReloadApplyOutcome::RunningRequired);
    assert!(!paused_again.applied);
    assert!(child.drain_until_line("TICK:V2", Duration::from_secs(3)));
    session.cleanup_session(51);
    assert!(!socket_path.exists());
    drop(child);

    // Restart target/session: new session applies cleanly after running gate.
    let env = session
        .prepare_launch_environment(
            52,
            &hot_reload_dir,
            &app_dll,
            vec![HotReloadSourceFile::new(
                program_path_string.clone(),
                baseline_text.clone(),
            )],
        )
        .expect("prepare restarted session");
    let mut restarted = ChildGuard::spawn(&app_dll, &env);
    assert!(restarted.wait_for_line("START:V1", Duration::from_secs(10)));
    let applied_v3 = session.apply_code_changes_checked(
        52,
        vec![HotReloadSourceFile::new(
            program_path_string.clone(),
            updated_v3,
        )],
        None,
        &|| true,
    );
    assert_eq!(applied_v3.outcome, HotReloadApplyOutcome::Applied);
    assert!(applied_v3.applied);
    assert!(restarted.drain_until_line("TICK:V3", Duration::from_secs(5)));
    session.cleanup_session(52);
    drop(restarted);
}

#[test]
fn hot_reload_reports_uncertain_when_the_acknowledgement_is_lost() {
    let temp = TempDir::new("uncertain");
    let (program_path, app_dll) = build_debug_app(&temp);
    let program_path_string = program_path.to_string_lossy().into_owned();
    let baseline_text = fs::read_to_string(&program_path).unwrap();
    let updated_text = baseline_text.replace("return \"V1\";", "return \"V2\";");
    let Some(hot_reload_dir) = bundled_hot_reload_dir() else {
        return;
    };
    let session = Arc::new(HotReloadSession::new());
    let env = session
        .prepare_launch_environment(
            60,
            &hot_reload_dir,
            &app_dll,
            vec![HotReloadSourceFile::new(
                program_path_string.clone(),
                baseline_text,
            )],
        )
        .expect("prepare uncertain session");
    let socket_path = PathBuf::from(
        env.iter()
            .find(|variable| variable.key == "MINK_HOT_RELOAD_SOCKET")
            .expect("socket env")
            .value
            .clone(),
    );
    let (apply_tx, apply_rx) = mpsc::channel();
    let (release_tx, release_rx) = mpsc::channel();
    let hook = spawn_fake_hook(socket_path, apply_tx, release_rx, false);
    let running = Arc::new(AtomicBool::new(true));
    let running_for_apply = Arc::clone(&running);
    let apply_session = Arc::clone(&session);
    let (result_tx, result_rx) = mpsc::channel();
    let apply_thread = thread::spawn(move || {
        let result = apply_session.apply_code_changes_checked(
            60,
            vec![HotReloadSourceFile::new(
                program_path_string.clone(),
                updated_text.clone(),
            )],
            None,
            &move || running_for_apply.load(Ordering::SeqCst),
        );
        let _ = result_tx.send(result.clone());
        result
    });
    if let Err(error) = apply_rx.recv_timeout(Duration::from_secs(20)) {
        let early = result_rx.try_recv();
        panic!("hook apply request not dispatched: {error}; result={early:?}");
    }
    running.store(false, Ordering::SeqCst);
    let _ = release_tx.send(());
    let result = apply_thread.join().expect("apply thread");
    assert_eq!(result.outcome, HotReloadApplyOutcome::Uncertain);
    assert!(!result.applied);
    assert_eq!(result.applied_file_count, 0);
    assert!(result.requires_rebuild_and_restart);
    assert!(result
        .error_message
        .as_deref()
        .is_some_and(|message| message.to_lowercase().contains("uncertain")));
    assert!(result.summary.to_lowercase().contains("rebuild"));
    assert!(result.summary.to_lowercase().contains("restart"));

    // Once uncertain, further Hot Reload is disabled for this process until restart.
    running.store(true, Ordering::SeqCst);
    let retry = session.apply_code_changes_checked(
        60,
        vec![HotReloadSourceFile::new(
            program_path.to_string_lossy().into_owned(),
            fs::read_to_string(&program_path).unwrap().replace("return \"V1\";", "return \"V2\";"),
        )],
        None,
        &|| true,
    );
    assert!(!retry.applied);
    assert_eq!(retry.outcome, HotReloadApplyOutcome::Uncertain);
    assert!(retry.requires_rebuild_and_restart);
    assert!(retry.summary.to_lowercase().contains("disabled"));
    session.cleanup_session(60);
    let apply_count = hook.join().expect("fake hook join");
    assert_eq!(apply_count, 1, "disabled retry must not dispatch another apply");
}

#[test]
fn hot_reload_reports_applied_when_acknowledged_before_a_stop() {
    let temp = TempDir::new("acknowledged");
    let (program_path, app_dll) = build_debug_app(&temp);
    let program_path_string = program_path.to_string_lossy().into_owned();
    let baseline_text = fs::read_to_string(&program_path).unwrap();
    let updated_text = baseline_text.replace("return \"V1\";", "return \"V2\";");
    let Some(hot_reload_dir) = bundled_hot_reload_dir() else {
        return;
    };
    let session = Arc::new(HotReloadSession::new());
    let env = session
        .prepare_launch_environment(
            60,
            &hot_reload_dir,
            &app_dll,
            vec![HotReloadSourceFile::new(
                program_path_string.clone(),
                baseline_text,
            )],
        )
        .expect("prepare uncertain session");
    let socket_path = PathBuf::from(
        env.iter()
            .find(|variable| variable.key == "MINK_HOT_RELOAD_SOCKET")
            .expect("socket env")
            .value
            .clone(),
    );
    let (apply_tx, apply_rx) = mpsc::channel();
    let (release_tx, release_rx) = mpsc::channel();
    let hook = spawn_fake_hook(socket_path, apply_tx, release_rx, true);
    let running = Arc::new(AtomicBool::new(true));
    let running_for_apply = Arc::clone(&running);
    let apply_session = Arc::clone(&session);
    let (result_tx, result_rx) = mpsc::channel();
    let apply_thread = thread::spawn(move || {
        let result = apply_session.apply_code_changes_checked(
            60,
            vec![HotReloadSourceFile::new(
                program_path_string.clone(),
                updated_text.clone(),
            )],
            None,
            &move || running_for_apply.load(Ordering::SeqCst),
        );
        let _ = result_tx.send(result.clone());
        result
    });
    if let Err(error) = apply_rx.recv_timeout(Duration::from_secs(20)) {
        let early = result_rx.try_recv();
        panic!("hook apply request not dispatched: {error}; result={early:?}");
    }
    running.store(false, Ordering::SeqCst);
    let _ = release_tx.send(());
    let result = apply_thread.join().expect("apply thread");
    assert_eq!(result.outcome, HotReloadApplyOutcome::Applied, "{}", result.summary);
    assert!(result.applied);
    assert!(!result.requires_rebuild_and_restart);
    session.cleanup_session(60);
    assert_eq!(hook.join().expect("fake hook join"), 1);
}

/// App -> Lib -> Lib2, with a file linked into Lib from outside its folder.
fn build_solution(temp: &TempDir) -> (PathBuf, PathBuf) {
    let project = |name: &str, extra: &str| {
        let dir = temp.path().join(name);
        fs::create_dir_all(&dir).unwrap();
        fs::write(
            dir.join(format!("{name}.csproj")),
            format!(
                "<Project Sdk=\"Microsoft.NET.Sdk\"><PropertyGroup><TargetFramework>net9.0</TargetFramework><ImplicitUsings>enable</ImplicitUsings></PropertyGroup>{extra}</Project>"
            ),
        )
        .unwrap();
        dir
    };
    fs::write(
        temp.path().join("NuGet.config"),
        "<configuration><packageSources><clear /></packageSources></configuration>",
    )
    .unwrap();
    fs::write(
        temp.path().join("Linked.cs"),
        "public static class Linked { public static string Value() { return \"K1\"; } }\n",
    )
    .unwrap();
    let lib2 = project("Lib2", "");
    fs::write(
        lib2.join("Deep.cs"),
        "public static class Deep { public static string Value() { return \"D1\"; } }\n",
    )
    .unwrap();
    let lib = project(
        "Lib",
        "<ItemGroup><ProjectReference Include=\"../Lib2/Lib2.csproj\" /><Compile Include=\"../Linked.cs\" /></ItemGroup>",
    );
    fs::write(
        lib.join("Middle.cs"),
        "public static class Middle { public static string Value() { return \"M1\" + Deep.Value() + Linked.Value(); } }\n",
    )
    .unwrap();
    let app = project(
        "App",
        "<PropertyGroup><OutputType>Exe</OutputType></PropertyGroup><ItemGroup><ProjectReference Include=\"../Lib/Lib.csproj\" /></ItemGroup>",
    );
    fs::write(
        app.join("Program.cs"),
        r#"class Program {
    static string Own() { return "A1"; }
    static void Main() {
        for (int i = 0; i < 1200; i++) {
            Console.WriteLine("TICK:" + Own() + ":" + Middle.Value());
            Console.Out.Flush();
            Thread.Sleep(50);
        }
    }
}
"#,
    )
    .unwrap();
    let build = Command::new("dotnet")
        .args(["build", "-c", "Debug", "--nologo", "-v:q", "-p:RestoreIgnoreFailedSources=true"])
        .current_dir(&app)
        .env("DOTNET_CLI_TELEMETRY_OPTOUT", "1")
        .env("DOTNET_NOLOGO", "1")
        .output()
        .expect("run dotnet build");
    assert!(
        build.status.success(),
        "{}",
        String::from_utf8_lossy(&build.stdout)
    );
    (app.join("App.csproj"), app.join("bin/Debug/net9.0/App.dll"))
}

fn edited(path: &Path, from: &str, to: &str) -> HotReloadSourceFile {
    let text = fs::read_to_string(path).unwrap();
    assert!(text.contains(from), "{from} not in {}", path.display());
    HotReloadSourceFile::new(
        fs::canonicalize(path).unwrap().to_string_lossy(),
        text.replace(from, to),
    )
}

fn prepare_solution(session: &HotReloadSession, id: u64, hot_reload_dir: &Path, project: &Path, program: &Path) -> Vec<mink_runtime::debug::model::DebugEnvVar> {
    let (project, program) = (project.to_path_buf(), program.to_path_buf());
    session
        .prepare_launch_modules(id, hot_reload_dir, move || {
            load_project_modules(&project, &program, "Debug", Some("net9.0"))
        })
        .expect("prepare solution")
}

#[test]
fn live_referenced_libraries_reload_atomically_and_repeatedly() {
    let Some(hot_reload_dir) = bundled_hot_reload_dir() else {
        return;
    };
    let temp = TempDir::new("solution");
    let (project, program) = build_solution(&temp);
    let session = HotReloadSession::new();
    let env = prepare_solution(&session, 70, &hot_reload_dir, &project, &program);
    let mut child = ChildGuard::spawn(&program, &env);
    let pid = child.pid();
    let wait = Duration::from_secs(10);
    assert!(child.wait_for_line("TICK:A1:M1D1K1", wait), "{}", child.stderr_text());

    let deep = temp.path().join("Lib2/Deep.cs");
    let first = session.apply_code_changes(70, vec![edited(&deep, "D1", "D2")], None);
    assert!(first.applied, "{}", first.summary);
    assert_eq!(first.applied_file_count, 1);
    assert_eq!(first.modules.len(), 1);
    assert_eq!(first.modules[0].assembly_name, "Lib2");
    assert!(child.wait_for_line("TICK:A1:M1D2K1", wait));

    // A second generation chains on the first; the linked file belongs to Lib.
    let linked = temp.path().join("Linked.cs");
    let second = session.apply_code_changes(
        70,
        vec![edited(&deep, "D1", "D3"), edited(&linked, "K1", "K2")],
        None,
    );
    assert!(second.applied, "{}", second.summary);
    assert_eq!(second.batch_id, 2);
    assert!(child.wait_for_line("TICK:A1:M1D3K2", wait));

    // A compile error in one module blocks the valid edit in another.
    let middle = temp.path().join("Lib/Middle.cs");
    let app = temp.path().join("App/Program.cs");
    let rejected = session.apply_code_changes(
        70,
        vec![
            edited(&middle, "\"M1\"", "Missing"),
            edited(&app, "A1", "A2"),
        ],
        None,
    );
    assert_eq!(rejected.outcome, HotReloadApplyOutcome::Rejected);
    assert!(!rejected.applied);
    assert!(rejected.summary.contains("Lib:"), "{}", rejected.summary);
    let status = |name: &str| {
        rejected
            .modules
            .iter()
            .find(|module| module.assembly_name == name)
            .map(|module| module.status)
    };
    assert_eq!(status("Lib"), Some(HotReloadModuleStatus::Failed));
    assert_eq!(status("App"), Some(HotReloadModuleStatus::Unattempted));

    let retry = session.apply_code_changes(70, vec![edited(&app, "A1", "A3")], None);
    assert!(retry.applied, "{}", retry.summary);
    assert!(child.wait_for_line("TICK:A3:M1D3K2", wait));
    assert_eq!(child.pid(), pid);
    assert!(child.is_alive());
    session.cleanup_session(70);
}

#[test]
fn a_rejected_second_module_reports_a_partial_update_and_turns_hot_reload_off() {
    let Some(hot_reload_dir) = bundled_hot_reload_dir() else {
        return;
    };
    let temp = TempDir::new("partial");
    let (project, program) = build_solution(&temp);
    let session = HotReloadSession::new();
    let env = prepare_solution(&session, 71, &hot_reload_dir, &project, &program);
    let socket = env
        .iter()
        .find(|variable| variable.key == "MINK_HOT_RELOAD_SOCKET")
        .map(|variable| PathBuf::from(&variable.value))
        .unwrap();
    let hook = thread::spawn(move || {
        let mut stream = UnixStream::connect(&socket).expect("connect fake hook");
        let reader = BufReader::new(stream.try_clone().unwrap());
        let mut applies = 0;
        for line in reader.lines().map_while(Result::ok) {
            let request: Value = serde_json::from_str(&line).unwrap();
            let id = request["id"].clone();
            let response = if request["command"] == "capabilities" {
                json!({"id": id, "ok": true, "is_supported": true, "assemblies": []})
            } else {
                applies += 1;
                json!({"id": id, "ok": applies == 1, "error": "refused by the runtime"})
            };
            writeln!(stream, "{response}").unwrap();
        }
        applies
    });

    let deep = temp.path().join("Lib2/Deep.cs");
    let app = temp.path().join("App/Program.cs");
    let result = session.apply_code_changes(
        71,
        vec![edited(&deep, "D1", "D2"), edited(&app, "A1", "A2")],
        None,
    );
    assert_eq!(result.outcome, HotReloadApplyOutcome::PartiallyApplied, "{}", result.summary);
    assert!(!result.applied && result.requires_rebuild_and_restart);
    let statuses: Vec<_> = result.modules.iter().map(|module| module.status).collect();
    assert_eq!(
        statuses,
        [HotReloadModuleStatus::Acknowledged, HotReloadModuleStatus::Failed]
    );
    let after = session.apply_code_changes(71, vec![edited(&deep, "D1", "D3")], None);
    assert!(!after.applied);
    assert!(after.summary.contains("disabled"));
    session.cleanup_session(71);
    assert_eq!(hook.join().unwrap(), 2);
}
