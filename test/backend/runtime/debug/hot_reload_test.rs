use std::fs;
use std::io::{BufRead, BufReader, Read};
use std::os::unix::fs::FileTypeExt;
use std::path::{Path, PathBuf};
use std::process::{Child, Command, Stdio};
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::mpsc;
use std::thread;
use std::time::{Duration, Instant};

use mink_runtime::debug::hot_reload::{HotReloadSession, HotReloadSourceFile};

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
