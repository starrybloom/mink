//! WorkspaceTools debug bridge: trust gates, breakpoint/exception persistence,
//! watches/pinned DataTips, console/history/diagnostics defaults, and shutdown.

use std::env;
use std::fs;
use std::os::unix::fs::PermissionsExt;
use std::path::{Path, PathBuf};
use std::process::Command;
use std::sync::atomic::{AtomicU64, Ordering};
use std::time::{Duration, Instant};

use mink_runtime::debug::model::{
    CpuFrameSourceUnavailableReason, DebugAttachRequest, DebugConsoleCategory, DebugEnvVar,
    DebugLaunchRequest, DebugSessionSnapshot, DebugSessionStage, DebugStopReason,
    ExceptionCapabilities, FunctionBreakpointSpec, SourceBreakpointSpec,
};
use mink_runtime::tools::WorkspaceTools;

static NEXT_TEMP: AtomicU64 = AtomicU64::new(0);

struct TempDir {
    path: PathBuf,
}

impl TempDir {
    fn new(label: &str) -> Self {
        let id = NEXT_TEMP.fetch_add(1, Ordering::Relaxed);
        let path = env::temp_dir().join(format!(
            "mink-debug-runtime-{label}-{}-{id}",
            std::process::id()
        ));
        fs::create_dir_all(&path).expect("create temp dir");
        Self {
            path: fs::canonicalize(&path).unwrap_or(path),
        }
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

fn find_live_netcoredbg() -> Option<PathBuf> {
    let candidates = [
        env::var_os("NETCOREDBG_PATH").map(PathBuf::from),
        env::var_os("MINK_PATCHED_NETCOREDBG_DIR")
            .map(|dir| PathBuf::from(dir).join("netcoredbg")),
        env::var_os("HOME").map(|home| PathBuf::from(home).join(".mink/tools/netcoredbg/netcoredbg")),
        env::var_os("HOME")
            .map(|home| PathBuf::from(home).join(".mink/tools/netcoredbg/netcoredbg/netcoredbg")),
        Some(
            Path::new(env!("CARGO_MANIFEST_DIR"))
                .join("../../../src/desktop/features/Resources/netcoredbg/netcoredbg"),
        ),
    ];
    for candidate in candidates.into_iter().flatten() {
        if candidate.is_file() {
            return Some(candidate);
        }
        let nested = candidate.join("netcoredbg");
        if nested.is_file() {
            return Some(nested);
        }
    }
    None
}

fn live_dotnet_framework() -> Option<String> {
    let output = Command::new("dotnet").arg("--version").output().ok()?;
    if !output.status.success() {
        return None;
    }
    let version = String::from_utf8_lossy(&output.stdout);
    let major = version.trim().split('.').next()?;
    if major.is_empty() || !major.chars().all(|c| c.is_ascii_digit()) {
        return None;
    }
    Some(format!("net{major}.0"))
}

fn build_live_app(
    temp: &TempDir,
    framework: &str,
    project_name: &str,
    files: &[(&str, &str)],
) -> (PathBuf, PathBuf) {
    let workspace = temp.path().join("workspace");
    fs::create_dir_all(&workspace).unwrap();
    let project = workspace.join(format!("{project_name}.csproj"));
    fs::write(
        &project,
        format!(
            r#"<Project Sdk="Microsoft.NET.Sdk">
  <PropertyGroup>
    <OutputType>Exe</OutputType>
    <TargetFramework>{framework}</TargetFramework>
    <Nullable>disable</Nullable>
    <ImplicitUsings>enable</ImplicitUsings>
    <DebugType>portable</DebugType>
  </PropertyGroup>
</Project>
"#
        ),
    )
    .unwrap();
    fs::write(
        workspace.join("NuGet.config"),
        "<configuration><packageSources><clear /></packageSources></configuration>",
    )
    .unwrap();
    for (name, body) in files {
        fs::write(workspace.join(name), body).unwrap();
    }
    let build = Command::new("dotnet")
        .args([
            "build",
            "-c",
            "Debug",
            "--nologo",
            "-v:q",
            "-p:RestoreIgnoreFailedSources=true",
        ])
        .current_dir(&workspace)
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
    let program = workspace
        .join("bin")
        .join("Debug")
        .join(framework)
        .join(format!("{project_name}.dll"));
    assert!(program.is_file(), "missing {}", program.display());
    (project, program)
}

fn live_launch_request(
    project: &Path,
    program: &Path,
    netcoredbg: &Path,
    framework: &str,
) -> DebugLaunchRequest {
    let workspace = project.parent().unwrap();
    let mut request = launch_request(&program.to_string_lossy());
    request.project_path = project.to_string_lossy().into_owned();
    request.target_path = request.project_path.clone();
    request.working_dir = workspace.to_string_lossy().into_owned();
    request.framework = Some(framework.to_string());
    request.just_my_code = true;
    request.hot_reload_enabled = false;
    request.diagnostic_tools_enabled = false;
    request.bundled_debugger_dir = netcoredbg
        .parent()
        .map(|dir| dir.to_string_lossy().into_owned());
    request.bundled_hot_reload_dir = None;
    request
}

fn wait_for_live_session(
    tools: &WorkspaceTools,
    session_id: u64,
    timeout: Duration,
    predicate: impl Fn(&DebugSessionSnapshot) -> bool,
) -> DebugSessionSnapshot {
    let deadline = Instant::now() + timeout;
    loop {
        if let Some(snapshot) = tools
            .debug_list_sessions()
            .into_iter()
            .find(|snapshot| snapshot.session_id == session_id && predicate(snapshot))
        {
            return snapshot;
        }
        assert!(
            Instant::now() < deadline,
            "timed out waiting for debug session {session_id}; last: {:?}",
            tools
                .debug_list_sessions()
                .into_iter()
                .find(|snapshot| snapshot.session_id == session_id)
        );
        std::thread::sleep(Duration::from_millis(25));
    }
}

fn live_variable_value(
    tools: &WorkspaceTools,
    session_id: u64,
    stop_generation: u64,
    frame_id: i64,
    name: &str,
) -> String {
    let variables = tools
        .debug_get_variables(session_id, stop_generation, frame_id, None, None, None)
        .unwrap_or_else(|| panic!("no variables snapshot for frame {frame_id}"));
    variables
        .locals
        .iter()
        .chain(variables.autos.iter())
        .find(|variable| variable.name == name)
        .map(|variable| variable.value.clone())
        .unwrap_or_else(|| panic!("missing variable {name} in {variables:?}"))
}

fn launch_request(program: &str) -> DebugLaunchRequest {
    DebugLaunchRequest {
        project_path: "/tmp/App/App.csproj".to_string(),
        target_path: "/tmp/App/App.csproj".to_string(),
        program_path: program.to_string(),
        working_dir: "/tmp/App".to_string(),
        args: Vec::new(),
        env: Vec::new(),
        configuration: "Debug".to_string(),
        framework: None,
        profile_name: None,
        stop_at_entry: false,
        just_my_code: true,
        step_over_properties_and_operators: true,
        hot_reload_enabled: true,
        diagnostic_tools_enabled: true,
        bundled_debugger_dir: None,
        bundled_hot_reload_dir: None,
        application_input: false,
        application_url: None,
        launch_browser: false,
        launch_url: None,
    }
}

#[test]
fn restricted_workspace_blocks_process_launching_debug_methods_without_spawning() {
    let temp = TempDir::new("restricted");
    let workspace = temp.path().join("workspace");
    fs::create_dir_all(&workspace).unwrap();
    let tools = WorkspaceTools::new(
        workspace.to_string_lossy().into_owned(),
        temp.path().join("storage").to_string_lossy().into_owned(),
    );
    assert!(!tools.is_trusted());

    let launch = tools.debug_launch(launch_request("/tmp/App/App.dll"));
    assert!(!launch.started);
    assert_eq!(launch.error_state.as_deref(), Some("restricted"));
    assert!(launch.message.to_lowercase().contains("restricted"));
    assert!(launch.session_id.is_none());

    let attach = tools.debug_attach(DebugAttachRequest {
        pid: 1,
        process_name: None,
        just_my_code: true,
        step_over_properties_and_operators: true,
        diagnostic_tools_enabled: true,
        bundled_debugger_dir: None,
    });
    assert!(!attach.started);
    assert_eq!(attach.error_state.as_deref(), Some("restricted"));

    let restart = tools.debug_restart(99);
    assert!(!restart.started);
    assert_eq!(restart.error_state.as_deref(), Some("restricted"));

    let hot_reload = tools.debug_apply_hot_reload(
        99,
        vec![DebugEnvVar {
            key: "/tmp/App/Program.cs".to_string(),
            value: "class Program {}".to_string(),
        }],
    );
    assert!(!hot_reload.applied);
    assert!(hot_reload.error_message.is_some());
    assert!(!hot_reload.requires_rebuild_and_restart);

    let snapshot = tools.debug_take_memory_snapshot(99);
    assert_eq!(snapshot.status, "blocked");
    assert!(snapshot.error_message.as_deref().is_some_and(|m| m.contains("restricted")));

    assert!(!tools.debug_set_cpu_profiling(99, true));
    assert!(tools.debug_get_web_launch_state(99).is_none());
    assert!(tools.debug_recheck_web_launch_certificate(99).is_none());
    assert!(tools.debug_list_sessions().is_empty());
}

#[test]
fn debug_persistence_surfaces_work_while_restricted_and_round_trip() {
    let temp = TempDir::new("persistence");
    let workspace = temp.path().join("workspace");
    fs::create_dir_all(&workspace).unwrap();
    let storage = temp.path().join("storage");
    let tools = WorkspaceTools::new(
        workspace.to_string_lossy().into_owned(),
        storage.to_string_lossy().into_owned(),
    );
    assert!(!tools.is_trusted());

    let source_path = workspace.join("Program.cs");
    fs::write(&source_path, "class Program { static void Main() {} }\n").unwrap();
    let canonical_source = source_path.to_string_lossy().into_owned();

    let toggled = tools.debug_toggle_source_breakpoint(canonical_source.clone(), 1, None);
    assert_eq!(toggled.breakpoints.len(), 1);
    let breakpoint_id = toggled.breakpoints[0].id.clone();
    assert!(toggled.breakpoints[0].enabled);

    let disabled = tools.debug_set_breakpoint_enabled(breakpoint_id.clone(), false);
    assert!(!disabled.breakpoints[0].enabled);
    let all_enabled = tools.debug_set_all_breakpoints_enabled(true);
    assert!(all_enabled.breakpoints.iter().all(|bp| bp.enabled));

    let upserted = tools.debug_upsert_source_breakpoint(SourceBreakpointSpec {
        id: None,
        canonical_path: canonical_source.clone(),
        requested_line: 1,
        enabled: true,
        condition: Some("true".to_string()),
        hit_count_operator: None,
        hit_count_value: None,
    }, None);
    assert!(upserted.breakpoints.iter().any(|bp| bp.condition.as_deref() == Some("true")));

    let function = tools.debug_upsert_function_breakpoint(FunctionBreakpointSpec {
        id: None,
        function_name: "Program.Main".to_string(),
        enabled: true,
        condition: None,
    });
    assert!(function.breakpoints.iter().any(|bp| bp.function_name.as_deref() == Some("Program.Main")));
    assert_eq!(tools.debug_list_breakpoints(Some("Main".to_string())).len(), 1);
    assert!(tools.debug_delete_breakpoint(breakpoint_id).breakpoints.len() >= 1);
    assert!(tools.debug_delete_all_breakpoints().breakpoints.is_empty());

    let defaults = tools.debug_list_exception_rules(None);
    assert!(!defaults.is_empty());
    let updated = tools.debug_set_exception_rule(
        "System.NullReferenceException".to_string(),
        true,
        false,
    );
    assert!(updated
        .iter()
        .any(|rule| rule.exception_type == "System.NullReferenceException" && rule.break_when_thrown));
    let custom = tools.debug_add_custom_exception_rule("MyApp.CustomError".to_string());
    assert!(custom.error_message.is_none(), "{custom:?}");
    assert!(custom
        .rules
        .iter()
        .any(|rule| rule.exception_type == "MyApp.CustomError" && rule.is_custom));
    let duplicate = tools.debug_add_custom_exception_rule("MyApp.CustomError".to_string());
    assert!(duplicate.error_message.is_some());
    assert_eq!(duplicate.rules, custom.rules);
    let invalid = tools.debug_add_custom_exception_rule("My App.Bad".to_string());
    assert!(invalid.error_message.is_some());
    assert_eq!(invalid.rules, custom.rules);
    let removed = tools.debug_remove_custom_exception_rule("MyApp.CustomError".to_string());
    assert!(!removed.iter().any(|rule| rule.exception_type == "MyApp.CustomError"));
    let category = tools.debug_set_exception_category(
        "Common Language Runtime Exceptions".to_string(),
        true,
        false,
    );
    assert!(!category.is_empty());
    assert!(category
        .iter()
        .all(|rule| rule.break_when_thrown && !rule.break_on_user_unhandled));
    let restored = tools.debug_restore_default_exception_rules();
    assert!(restored
        .iter()
        .all(|rule| !rule.break_when_thrown && !rule.is_custom));
    let capabilities: ExceptionCapabilities = tools.debug_exception_capabilities(None);
    assert!(!capabilities.is_known);
    assert!(!capabilities.supports_thrown);
    assert!(!capabilities.supports_user_unhandled);
    assert!(!capabilities.supports_per_type_filters);
    assert!(!capabilities.explanation.trim().is_empty());
    assert!(!capabilities.explanation.to_lowercase().contains("does not support"));

    let watches = tools.debug_add_watch("total".to_string());
    assert_eq!(watches.len(), 1);
    let watch_id = watches[0].id.clone();
    assert!(watches[0].is_stale);
    let renamed = tools.debug_update_watch(watch_id.clone(), "count".to_string());
    assert_eq!(renamed[0].expression, "count");
    assert_eq!(tools.debug_list_watches(None, None, None).len(), 1);
    assert!(tools.debug_remove_watch(watch_id).is_empty());
    assert!(tools.debug_clear_watches().is_empty());

    let pinned = tools.debug_pin_datatip(canonical_source.clone(), 1, "x".to_string(), None);
    assert_eq!(pinned.len(), 1);
    let pin_id = pinned[0].id.clone();
    let updated_pin = tools.debug_update_pinned_datatip(
        pin_id.clone(),
        Some("note".to_string()),
        Some(10.0),
        Some(20.0),
        Some(true),
    );
    assert_eq!(updated_pin[0].note, "note");
    assert_eq!(updated_pin[0].offset_x, 10.0);
    assert!(updated_pin[0].collapsed);
    assert_eq!(
        tools
            .debug_list_pinned_datatips(None, None, None, Some(canonical_source.clone()), None)
            .len(),
        1
    );
    assert!(tools.debug_unpin_datatip(pin_id).is_empty());
    assert!(tools.debug_clear_pinned_datatips().is_empty());

    assert!(tools.debug_query_console(42, Vec::new(), None).is_empty());
    tools.debug_clear_console(42);
    assert!(tools.debug_console_history(42).is_empty());

    let navigation = tools.debug_historical_navigation_state(42);
    assert_eq!(navigation.total_snapshots, 0);
    assert!(!navigation.live_reverse_execution_supported);
    assert!(tools.debug_list_historical_snapshots(42).is_empty());
    assert!(tools.debug_step_backward(42).is_none());
    assert!(tools.debug_step_forward(42).is_none());
    assert!(tools.debug_select_historical_snapshot(42, 1).is_none());
    tools.debug_set_historical_budget(8);
    assert_eq!(tools.debug_return_to_live(42).total_snapshots, 0);

    assert!(tools.debug_query_timeline_events(42, Vec::new(), None, None, None).is_empty());
    let eviction = tools.debug_timeline_eviction_info(42);
    assert_eq!(eviction.evicted_count, 0);
    assert!(tools.debug_get_telemetry_samples(42, None, None).is_empty());
    tools.debug_set_telemetry_recording(42, false);

    assert!(tools.debug_list_memory_snapshots(42).is_empty());
    let comparison = tools.debug_compare_memory_snapshots(42, 1, None, None, false);
    assert!(comparison.error_message.is_some());

    let profile = tools.debug_get_cpu_profile(42, None, None, true, false);
    assert_eq!(profile.session_id, 42);
    assert!(!profile.is_recording);
    let stale_resolution = tools.debug_resolve_cpu_frame_source(999, None, false, false);
    assert!(!stale_resolution.resolved);
    assert_eq!(
        stale_resolution.unavailable_reason,
        Some(CpuFrameSourceUnavailableReason::SessionUnavailable)
    );
    let stale_session_resolution = tools.debug_resolve_cpu_frame_source(42, None, false, false);
    assert_eq!(
        stale_session_resolution.unavailable_reason,
        Some(CpuFrameSourceUnavailableReason::SessionUnavailable)
    );

    let missing = tools.debug_restart(12345);
    assert!(!missing.started);
    assert_eq!(missing.error_state.as_deref(), Some("restricted"));
    assert!(missing.message.to_lowercase().contains("restricted"));
    assert!(tools.debug_get_call_stack(999, 1, 1, true, false).is_empty());
    assert!(tools.debug_get_threads(999, 1).is_empty());
    assert!(tools.debug_get_variables(999, 1, 1, None, None, None).is_none());
    let set_var = tools.debug_set_variable(999, 1, 100, 1, "x".to_string(), "2".to_string());
    assert!(set_var.error_message.is_some());
    let quick = tools.debug_evaluate_quick_watch(999, 1, 1, "x".to_string());
    assert!(quick.error_message.is_some());
    assert!(tools.debug_evaluate_hover_datatip(999, 1, 1, "x".to_string()).is_none());
    assert!(tools.debug_get_exception_helper(999, 1).is_none());

    let immediate = tools.debug_evaluate_immediate(999, 1, 1, "?x".to_string());
    assert_eq!(
        immediate.category,
        mink_runtime::debug::model::DebugConsoleCategory::ReplError
    );
    assert!(immediate.message.contains("not found"));

    // Allow the trusted path to reach the session manager and fail cleanly.
    assert!(tools.grant());
    let trusted_restart = tools.debug_restart(12345);
    assert!(!trusted_restart.started);
    assert!(trusted_restart.message.contains("not found"));
    let missing_frame = tools.debug_run_to_frame(12345, 1);
    assert!(!missing_frame.started);
    assert_eq!(missing_frame.error_state.as_deref(), Some("failed"));
    assert!(missing_frame.message.contains("not found"));
}

#[test]
fn resolve_adapter_uses_bundled_directory_without_trust() {
    let temp = TempDir::new("adapter");
    let workspace = temp.path().join("workspace");
    fs::create_dir_all(&workspace).unwrap();
    let debugger_dir = temp.path().join("netcoredbg");
    fs::create_dir_all(&debugger_dir).unwrap();
    let exe = debugger_dir.join("netcoredbg");
    fs::write(&exe, "#!/bin/sh\necho 'NET Core debugger 3.2.0-1092'\n").unwrap();
    fs::set_permissions(&exe, fs::Permissions::from_mode(0o755)).unwrap();
    let hot_reload_dir = temp.path().join("hot-reload");
    fs::create_dir_all(&hot_reload_dir).unwrap();
    fs::write(hot_reload_dir.join("MinkHotReloadHook.dll"), b"hook").unwrap();
    fs::write(hot_reload_dir.join("MinkHotReloadDelta.dll"), b"delta").unwrap();

    let tools = WorkspaceTools::new(
        workspace.to_string_lossy().into_owned(),
        temp.path().join("storage").to_string_lossy().into_owned(),
    );
    assert!(!tools.is_trusted());
    let resolution = tools.debug_resolve_adapter(
        Some(debugger_dir.to_string_lossy().into_owned()),
        Some(hot_reload_dir.to_string_lossy().into_owned()),
    );
    assert!(resolution.available, "resolution: {:?}", resolution);
    assert_eq!(resolution.source, "bundled");
    assert_eq!(resolution.version.as_deref(), Some("3.2.0-1092"));
    assert_eq!(
        resolution.hot_reload_dir.as_deref(),
        Some(hot_reload_dir.to_string_lossy().as_ref())
    );

    // Process listing is read-only and available even while restricted.
    let _processes = tools.debug_list_processes(false, Some("definitely-not-a-real-process".to_string()));
    let _ = DebugStopReason::Breakpoint;
}

#[test]
fn live_workspace_tools_debug_session_wires_console_timeline_history_and_shutdown() {
    use std::process::Command;
    use std::sync::{Arc, Mutex};
    use std::time::{Duration, Instant};
    use mink_runtime::events::{Event, subscribe, unsubscribe};

    fn wait_until(timeout: Duration, mut predicate: impl FnMut() -> bool) -> bool {
        let deadline = Instant::now() + timeout;
        while Instant::now() < deadline {
            if predicate() {
                return true;
            }
            std::thread::sleep(Duration::from_millis(25));
        }
        predicate()
    }

    let temp = TempDir::new("live");
    let workspace = temp.path().join("app");
    fs::create_dir_all(&workspace).unwrap();
    fs::write(
        workspace.join("App.csproj"),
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
        workspace.join("NuGet.config"),
        "<configuration><packageSources><clear /></packageSources></configuration>",
    )
    .unwrap();
    let source = r#"using System;
using System.Diagnostics;

class Box { public int Value = 1; }
class Program {
    static void Main() {
        Console.WriteLine("hello-out");
        Debug.WriteLine("hello-debug");
        int count = 7;
        Inspect();
        Console.WriteLine(count);
    }
    static void Inspect() {
        int count = 2;
        var values = Enumerable.Range(0, 101).ToList();
        var stack = new Stack<int>(new[] { 1, 2, 3 });
        var map = new Dictionary<int, int> { [1] = 10, [2] = 20 };
        map.Remove(1);
        var queue = new Queue<int>(3);
        queue.Enqueue(1); queue.Enqueue(2); queue.Enqueue(3);
        queue.Dequeue(); queue.Enqueue(4);
        var array = values.ToArray();
        var box = new Box();
        int x = 1;
        Console.WriteLine(values[count]);
        Console.WriteLine("done " + x);
    }
}
"#;
    let source_path = workspace.join("Program.cs");
    fs::write(&source_path, source).unwrap();
    let breakpoint_line = source
        .lines()
        .position(|line| line.contains("int x = 1;"))
        .unwrap() as u32
        + 1;
    let build = Command::new("dotnet")
        .args(["build", "-c", "Debug", "--nologo", "-v:q"])
        .current_dir(&workspace)
        .env("DOTNET_CLI_TELEMETRY_OPTOUT", "1")
        .env("DOTNET_NOLOGO", "1")
        .env("DOTNET_SKIP_FIRST_TIME_EXPERIENCE", "1")
        .output()
        .expect("dotnet build");
    assert!(
        build.status.success(),
        "dotnet build failed: {} {}",
        String::from_utf8_lossy(&build.stdout),
        String::from_utf8_lossy(&build.stderr)
    );
    let program_path = workspace.join("bin/Debug/net9.0/App.dll");

    let storage = temp.path().join("storage");
    let tools = WorkspaceTools::new(
        workspace.to_string_lossy().into_owned(),
        storage.to_string_lossy().into_owned(),
    );
    assert!(tools.grant());
    assert!(tools.is_trusted());
    let canonical = mink_runtime::debug::breakpoints::canonicalize_or_normalize(
        &source_path.to_string_lossy(),
    );
    let bp = tools.debug_toggle_source_breakpoint(canonical, breakpoint_line, None);
    assert_eq!(bp.breakpoints.len(), 1);

    let events: Arc<Mutex<Vec<Event>>> = Arc::new(Mutex::new(Vec::new()));
    let capture = Arc::clone(&events);
    let subscription = subscribe(move |event| {
        capture.lock().unwrap().push(event.clone());
    });

    let repo_root = Path::new(env!("CARGO_MANIFEST_DIR")).join("../../..");
    let bundled_debugger = repo_root.join("src/desktop/features/Resources/netcoredbg");
    let bundled_hot_reload = repo_root.join("src/desktop/features/Resources/hot-reload");
    let mut request = launch_request(&program_path.to_string_lossy());
    request.project_path = workspace.join("App.csproj").to_string_lossy().into_owned();
    request.target_path = workspace.join("App.csproj").to_string_lossy().into_owned();
    request.working_dir = workspace.to_string_lossy().into_owned();
    let hot_reload_provisioned = bundled_hot_reload
        .join("MinkHotReloadDelta.dll")
        .is_file();
    if hot_reload_provisioned {
        request.hot_reload_enabled = true;
        request.bundled_hot_reload_dir = Some(bundled_hot_reload.to_string_lossy().into_owned());
    } else {
        eprintln!(
            "skipping Hot Reload setup: bundled MinkHotReloadDelta.dll is not provisioned at {}; run `just hot-reload`",
            bundled_hot_reload.display()
        );
        request.hot_reload_enabled = false;
    }
    request.diagnostic_tools_enabled = true;
    request.bundled_debugger_dir = Some(bundled_debugger.to_string_lossy().into_owned());
    let result = tools.debug_launch(request);
    assert!(result.started, "launch failed: {}", result.message);
    let session_id = result.session_id.expect("session id");

    assert!(
        wait_until(Duration::from_secs(20), || {
            tools
                .debug_list_sessions()
                .into_iter()
                .any(|s| s.session_id == session_id && s.stage == mink_runtime::debug::model::DebugSessionStage::Paused)
        }),
        "session did not pause"
    );
    let snapshot = tools
        .debug_list_sessions()
        .into_iter()
        .find(|s| s.session_id == session_id)
        .unwrap();
    assert_eq!(snapshot.current_line, Some(breakpoint_line));
    assert_eq!(snapshot.stop_reason, Some(DebugStopReason::Breakpoint));
    // Hot Reload availability follows the adapter's supportsMinkHotReload
    // capability: old/unpatched netcoredbg sessions report false here.
    if hot_reload_provisioned {
        let _ = snapshot.hot_reload_supported;
    }
    // A normal breakpoint stop must never fabricate an Exception Helper payload.
    assert!(
        tools
            .debug_get_exception_helper(session_id, snapshot.stop_generation)
            .is_none(),
        "breakpoint stop must not return an exception helper"
    );

    assert!(
        wait_until(Duration::from_secs(5), || {
            !tools.debug_list_historical_snapshots(session_id).is_empty()
        }),
        "historical snapshot was not captured"
    );
    assert!(
        wait_until(Duration::from_secs(5), || {
            !tools
                .debug_query_timeline_events(session_id, Vec::new(), None, None, None)
                .is_empty()
        }),
        "timeline did not record events"
    );
    assert!(
        wait_until(Duration::from_secs(5), || {
            !tools.debug_query_console(session_id, Vec::new(), None).is_empty()
        }),
        "console did not record entries"
    );

    let console = tools.debug_query_console(session_id, Vec::new(), None);
    assert!(
        console.iter().any(|entry| entry.message.contains("hello-out")),
        "missing stdout console entry: {console:?}"
    );
    assert!(
        console.iter().any(|entry| entry.message.contains("hello-debug")),
        "missing debug write console entry: {console:?}"
    );
    let timeline = tools.debug_query_timeline_events(session_id, Vec::new(), None, None, None);
    assert!(
        timeline
            .iter()
            .any(|event| event.category == mink_runtime::debug::model::DiagnosticEventCategory::Output
                && event.detail.contains("hello-debug")),
        "missing Debug.WriteLine timeline highlight: {timeline:?} console={console:?}"
    );
    let snapshots = tools.debug_list_historical_snapshots(session_id);
    assert!(!snapshots.is_empty());
    assert!(
        timeline
            .iter()
            .any(|event| event.snapshot_id.is_some()),
        "timeline stop event should link a snapshot id"
    );
    assert!(
        timeline.iter().any(|event| event.stop_generation.is_some()
            && event.thread_id == snapshot.active_thread_id),
        "stop event should carry the paused thread: {timeline:?}"
    );
    assert!(
        timeline
            .iter()
            .filter(|event| event.stop_generation.is_none())
            .all(|event| event.thread_id.is_none()),
        "only stop events carry a thread: {timeline:?}"
    );

    // Diagnostic telemetry collector should be active for the debuggee PID.
    assert!(wait_until(Duration::from_secs(4), || {
        !tools.debug_get_telemetry_samples(session_id, None, None).is_empty()
    }), "telemetry samples did not arrive");

    let history = tools.debug_historical_navigation_state(session_id);
    assert!(history.total_snapshots >= 1);
    let backwards = tools.debug_step_backward(session_id);
    assert_eq!(backwards, None, "single snapshot leaves live mode");
    let live = tools.debug_return_to_live(session_id);
    assert_eq!(live.active_snapshot_index, None);

    let generation = snapshot.stop_generation;
    let frames = tools.debug_get_call_stack(
        session_id,
        generation,
        snapshot.active_thread_id.unwrap(),
        true,
        false,
    );
    let locals = |stop, frame| {
        tools
            .debug_get_variables(session_id, stop, frame, None, None, None)
            .unwrap()
            .locals
    };
    let inspect = |stop, frame| {
        let vars = locals(stop, frame);
        let list = vars.iter().find(|v| v.name == "values").unwrap();
        let rows = tools.debug_expand_variable(session_id, stop, list.variables_reference, vec![]);
        assert_eq!(rows[0].value, "0", "{rows:?}");
        assert_eq!(rows[99].value, "99");
        let tail = tools.debug_expand_variable(
            session_id,
            stop,
            rows[100].variables_reference,
            vec![list.variables_reference],
        );
        assert_eq!(tail[0].value, "100");
    };
    inspect(generation, frames[0].frame_id);

    let console_rows_since = |start: usize| {
        let captured = events.lock().unwrap();
        captured[start..]
            .iter()
            .filter_map(|event| match event {
                Event::DebugConsoleBatchAppended(batch) if batch.session_id == session_id => {
                    Some(batch.entries.clone())
                }
                _ => None,
            })
            .flatten()
            .collect::<Vec<_>>()
    };
    let history_before = tools.debug_console_history(session_id);

    // The Immediate result is returned separately from the console event batch.
    // Its sequence must still follow the input row so a UI that shows the
    // returned result first sorts the batch behind it.
    let batch_start = events.lock().unwrap().len();
    let output = tools.debug_evaluate_immediate(
        session_id,
        generation,
        frames[0].frame_id,
        "? count".to_string(),
    );
    assert_eq!(output.category, DebugConsoleCategory::ReplOutput, "{output:?}");
    assert!(!output.message.trim().is_empty(), "{output:?}");
    let rows = console_rows_since(batch_start);
    let input_index = rows
        .iter()
        .position(|entry| {
            entry.category == DebugConsoleCategory::ReplInput && entry.message == "? count"
        })
        .expect("input row must be in the console batch");
    let output_index = rows
        .iter()
        .position(|entry| {
            entry.seq == output.seq
                && entry.category == output.category
                && entry.message == output.message
        })
        .expect("returned result must be in the console batch");
    assert!(rows[input_index].seq < output.seq, "{rows:?} {output:?}");
    assert!(input_index < output_index, "{rows:?} {output:?}");

    let batch_start = events.lock().unwrap().len();
    let error = tools.debug_evaluate_immediate(
        session_id,
        generation,
        frames[0].frame_id,
        "unknownSymbol".to_string(),
    );
    assert_eq!(error.category, DebugConsoleCategory::ReplError, "{error:?}");
    let rows = console_rows_since(batch_start);
    let input_index = rows
        .iter()
        .position(|entry| {
            entry.category == DebugConsoleCategory::ReplInput && entry.message == "unknownSymbol"
        })
        .expect("input row must be in the error console batch");
    let error_index = rows
        .iter()
        .position(|entry| {
            entry.seq == error.seq
                && entry.category == error.category
                && entry.message == error.message
        })
        .expect("returned error must be in the error console batch");
    assert!(rows[input_index].seq < error.seq, "{rows:?} {error:?}");
    assert!(input_index < error_index, "{rows:?} {error:?}");
    let mut expected_history = history_before;
    expected_history.extend(["? count".to_string(), "unknownSymbol".to_string()]);
    assert_eq!(tools.debug_console_history(session_id), expected_history);

    let variables = locals(generation, frames[0].frame_id);
    let variable = |name| variables.iter().find(|v| v.name == name).unwrap();
    let children = |name| {
        tools.debug_expand_variable(
            session_id,
            generation,
            variable(name).variables_reference,
            vec![],
        )
    };
    assert_eq!(children("stack")[0].value, "3");
    assert_eq!(
        children("queue")
            .iter()
            .take(3)
            .map(|v| v.value.as_str())
            .collect::<Vec<_>>(),
        ["2", "3", "4"]
    );
    assert_eq!(variable("map").value, "Count = 1");
    assert_eq!(children("map")[0].value, "[2, 20]");
    assert_eq!(children("box")[0].value, "1");
    let changed = tools.debug_set_variable(
        session_id,
        generation,
        frames[0].frame_id,
        variable("box").variables_reference,
        "Value".into(),
        "8".into(),
    );
    assert!(changed.error_message.is_none(), "{changed:?}");
    assert_eq!(children("box")[0].value, "8");
    let more = children("array")[100].variables_reference;
    let tail = tools.debug_expand_variable(
        session_id,
        generation,
        more,
        vec![variable("array").variables_reference],
    );
    assert_eq!(tail[0].value, "100");
    let item = tools.debug_set_variable(
        session_id,
        generation,
        frames[0].frame_id,
        more,
        "[100]".into(),
        "88".into(),
    );
    assert!(item.error_message.is_none(), "{item:?}");
    let more = children("array")[100].variables_reference;
    let tail = tools.debug_expand_variable(
        session_id,
        generation,
        more,
        vec![variable("array").variables_reference],
    );
    assert_eq!(tail[0].value, "88");
    // Populate the stop cache for frame 1 before editing its local.
    let frame1_before = locals(generation, frames[1].frame_id);
    assert_eq!(
        frame1_before
            .iter()
            .find(|v| v.name == "count")
            .unwrap()
            .value,
        "7"
    );
    let edit = tools.debug_set_variable(
        session_id,
        generation,
        frames[1].frame_id,
        0,
        "count".into(),
        "42".into(),
    );
    assert!(edit.error_message.is_none(), "{edit:?}");
    for (frame, expected) in [(0, "2"), (1, "42")] {
        let vars = locals(generation, frames[frame].frame_id);
        assert_eq!(
            vars.iter().find(|v| v.name == "count").unwrap().value,
            expected
        );
    }
    tools.debug_step_over(session_id);
    assert!(wait_until(Duration::from_secs(8), || tools
        .debug_list_sessions()
        .iter()
        .any(|s| s.session_id == session_id
            && s.stop_generation > generation
            && s.active_frame_id.is_some())));
    let next = tools
        .debug_list_sessions()
        .into_iter()
        .find(|s| s.session_id == session_id)
        .unwrap();
    inspect(next.stop_generation, next.active_frame_id.unwrap());

    tools.debug_stop(session_id);
    assert!(
        wait_until(Duration::from_secs(8), || {
            tools.debug_list_sessions().into_iter().all(|s| {
                s.session_id != session_id
                    || s.stage == mink_runtime::debug::model::DebugSessionStage::Exited
            })
        }),
        "session did not stop cleanly"
    );

    // Shutdown closes remaining state and emits no orphaned collectors.
    tools.close();
    unsubscribe(subscription);
    let captured = events.lock().unwrap();
    assert!(
        captured.iter().any(|event| match event {
            Event::DebugConsoleBatchAppended(batch) if batch.session_id == session_id => batch
                .entries
                .iter()
                .any(|entry| {
                    entry.message.contains("hello-out") || entry.message == "? count"
                }),
            _ => false,
        })
    );
    assert!(
        captured.iter().any(|event| match event {
            Event::DebugTimelineBatchAppended(batch) if batch.session_id == session_id => batch
                .entries
                .iter()
                .any(|entry| entry.detail.contains("hello-debug")),
            _ => false,
        })
    );
}

#[test]
fn live_web_debug_launch_listens_on_profile_url_and_stop_frees_port_for_immediate_restart() {
    use std::net::{SocketAddr, TcpListener, TcpStream};
    use std::process::Command;
    use std::time::{Duration, Instant};
    use mink_runtime::debug::model::DebugWebLaunchPhase;

    fn wait_until(timeout: Duration, mut predicate: impl FnMut() -> bool) -> bool {
        let deadline = Instant::now() + timeout;
        while Instant::now() < deadline {
            if predicate() {
                return true;
            }
            std::thread::sleep(Duration::from_millis(25));
        }
        predicate()
    }

    let temp = TempDir::new("web-live");
    let workspace = temp.path().join("web");
    fs::create_dir_all(&workspace).unwrap();
    fs::write(
        workspace.join("Web.csproj"),
        r#"<Project Sdk="Microsoft.NET.Sdk.Web">
  <PropertyGroup>
    <TargetFramework>net9.0</TargetFramework>
    <Nullable>disable</Nullable>
    <ImplicitUsings>enable</ImplicitUsings>
  </PropertyGroup>
</Project>
"#,
    )
    .unwrap();
    fs::write(
        workspace.join("NuGet.config"),
        "<configuration><packageSources><clear /></packageSources></configuration>",
    )
    .unwrap();
    fs::write(
        workspace.join("Program.cs"),
        r#"var builder = WebApplication.CreateBuilder(args);
var app = builder.Build();
app.MapGet("/", () => "ok");
app.Run();
"#,
    )
    .unwrap();
    let build = Command::new("dotnet")
        .args([
            "build",
            "-c",
            "Debug",
            "--nologo",
            "-v:q",
            "-p:RestoreIgnoreFailedSources=true",
        ])
        .current_dir(&workspace)
        .env("DOTNET_CLI_TELEMETRY_OPTOUT", "1")
        .env("DOTNET_NOLOGO", "1")
        .env("DOTNET_SKIP_FIRST_TIME_EXPERIENCE", "1")
        .output()
        .expect("dotnet build");
    assert!(
        build.status.success(),
        "dotnet build failed: {} {}",
        String::from_utf8_lossy(&build.stdout),
        String::from_utf8_lossy(&build.stderr)
    );
    let program_path = workspace.join("bin/Debug/net9.0/Web.dll");
    assert!(program_path.is_file());
    let probe = TcpListener::bind("127.0.0.1:0").unwrap();
    let port = probe.local_addr().unwrap().port();
    drop(probe);
    let address: SocketAddr = format!("127.0.0.1:{port}").parse().unwrap();
    let application_url = format!("http://127.0.0.1:{port}");

    let storage = temp.path().join("storage");
    let tools = WorkspaceTools::new(
        workspace.to_string_lossy().into_owned(),
        storage.to_string_lossy().into_owned(),
    );
    assert!(tools.grant());
    let repo_root = Path::new(env!("CARGO_MANIFEST_DIR")).join("../../..");
    let bundled_debugger = repo_root.join("src/desktop/features/Resources/netcoredbg");
    let make_request = |profile_name: &str| {
        let mut request = launch_request(&program_path.to_string_lossy());
        request.project_path = workspace.join("Web.csproj").to_string_lossy().into_owned();
        request.target_path = workspace.join("Web.csproj").to_string_lossy().into_owned();
        request.working_dir = workspace.to_string_lossy().into_owned();
        request.configuration = "Debug".to_string();
        request.framework = Some("net9.0".to_string());
        request.profile_name = Some(profile_name.to_string());
        request.hot_reload_enabled = false;
        request.diagnostic_tools_enabled = false;
        request.bundled_debugger_dir = Some(bundled_debugger.to_string_lossy().into_owned());
        request.bundled_hot_reload_dir = None;
        request.application_url = Some(application_url.clone());
        request.launch_browser = false;
        request.launch_url = None;
        request
    };

    let result = tools.debug_launch(make_request("http"));
    assert!(result.started, "web launch failed: {}", result.message);
    let session_id = result.session_id.expect("session id");
    let state = tools
        .debug_get_web_launch_state(session_id)
        .expect("web launch state");
    assert_eq!(state.phase, DebugWebLaunchPhase::Disabled);
    assert!(
        wait_until(Duration::from_secs(20), || {
            TcpStream::connect_timeout(&address, Duration::from_millis(150)).is_ok()
        }),
        "Kestrel did not listen on profile applicationUrl {application_url}"
    );
    tools.debug_stop(session_id);
    assert!(
        wait_until(Duration::from_secs(10), || {
            tools.debug_list_sessions().into_iter().all(|snapshot| {
                snapshot.session_id != session_id
                    || snapshot.stage == mink_runtime::debug::model::DebugSessionStage::Exited
            })
        }),
        "web debug session did not stop"
    );
    let rebound = TcpListener::bind(address);
    assert!(
        rebound.is_ok(),
        "port {port} was not freed after stopping Kestrel: {rebound:?}"
    );
    drop(rebound);

    // Immediate F5 restart on the same port succeeds after teardown.
    let second = tools.debug_launch(make_request("https"));
    assert!(second.started, "restart web launch failed: {}", second.message);
    let second_id = second.session_id.expect("second session id");
    assert!(
        wait_until(Duration::from_secs(20), || {
            TcpStream::connect_timeout(&address, Duration::from_millis(150)).is_ok()
        }),
        "Kestrel did not rebind profile applicationUrl on immediate restart"
    );
    tools.debug_stop(second_id);
    assert!(
        wait_until(Duration::from_secs(10), || {
            TcpListener::bind(address).is_ok()
        }),
        "port {port} was not freed after stopping restarted Kestrel"
    );
    tools.close();
}

// #854: netcoredbg reports line 0 and no source for a function breakpoint.
#[test]
fn live_function_breakpoint_resolves_its_location_from_the_stop_frame() {
    use std::process::Command;
    use std::sync::{Arc, Mutex};
    use std::time::{Duration, Instant};
    use mink_runtime::debug::model::{DebugSessionStage, FunctionBreakpointSpec};
    use mink_runtime::events::{Event, subscribe, unsubscribe};

    let temp = TempDir::new("function-bp");
    let workspace = temp.path().join("app");
    fs::create_dir_all(&workspace).unwrap();
    fs::write(
        workspace.join("App.csproj"),
        r#"<Project Sdk="Microsoft.NET.Sdk">
  <PropertyGroup>
    <OutputType>Exe</OutputType>
    <TargetFramework>net9.0</TargetFramework>
  </PropertyGroup>
</Project>
"#,
    )
    .unwrap();
    fs::write(
        workspace.join("NuGet.config"),
        "<configuration><packageSources><clear /></packageSources></configuration>",
    )
    .unwrap();
    let source = r#"namespace Lib;
class Greeter {
    public static void Greet() {
        System.Console.WriteLine("hi");
    }
}
class Program {
    static void Main() {
        Greeter.Greet();
    }
}
"#;
    fs::write(workspace.join("Greeter.cs"), source).unwrap();
    let build = Command::new("dotnet")
        .args(["build", "-c", "Debug", "--nologo", "-v:q"])
        .current_dir(&workspace)
        .env("DOTNET_CLI_TELEMETRY_OPTOUT", "1")
        .output()
        .expect("dotnet build");
    assert!(build.status.success(), "dotnet build failed: {build:?}");

    let tools = WorkspaceTools::new(
        workspace.to_string_lossy().into_owned(),
        temp.path().join("storage").to_string_lossy().into_owned(),
    );
    assert!(tools.grant());
    tools.debug_upsert_function_breakpoint(FunctionBreakpointSpec {
        id: None,
        function_name: "Lib.Greeter.Greet".to_string(),
        enabled: true,
        condition: None,
    });

    let bindings = Arc::new(Mutex::new(Vec::new()));
    let capture = Arc::clone(&bindings);
    let subscription = subscribe(move |event| {
        if let Event::DebugBreakpointsUpdated(update) = event
            && update.workspace_path.contains("mink-debug-runtime-function-bp-")
        {
            *capture.lock().unwrap() = update.bindings.clone();
        }
    });
    let repo_root = Path::new(env!("CARGO_MANIFEST_DIR")).join("../../..");
    let mut request =
        launch_request(&workspace.join("bin/Debug/net9.0/App.dll").to_string_lossy());
    request.project_path = workspace.join("App.csproj").to_string_lossy().into_owned();
    request.target_path = request.project_path.clone();
    request.working_dir = workspace.to_string_lossy().into_owned();
    request.bundled_debugger_dir = Some(
        repo_root
            .join("src/desktop/features/Resources/netcoredbg")
            .to_string_lossy()
            .into_owned(),
    );
    let result = tools.debug_launch(request);
    assert!(result.started, "launch failed: {}", result.message);
    let session_id = result.session_id.expect("session id");

    let deadline = Instant::now() + Duration::from_secs(20);
    let location = loop {
        let resolved = bindings.lock().unwrap().iter().find_map(|binding| {
            Some((binding.source_path.clone()?, binding.bound_line?))
        });
        if resolved.is_some() || Instant::now() >= deadline {
            break resolved;
        }
        std::thread::sleep(Duration::from_millis(25));
    };
    let snapshot = tools
        .debug_list_sessions()
        .into_iter()
        .find(|session| session.session_id == session_id);
    tools.debug_stop(session_id);
    unsubscribe(subscription);

    let snapshot = snapshot.expect("session");
    assert_eq!(snapshot.stage, DebugSessionStage::Paused, "{snapshot:?}");
    let (path, line) = location.unwrap_or_else(|| panic!("not resolved: {snapshot:?}"));
    assert!(path.ends_with("Greeter.cs"), "{path}");
    assert_eq!(Some(line), snapshot.current_line);
}

// #1004: the helper's checkbox writes a rule under the type the helper names,
// and a rule only matches a full type name.
#[test]
fn live_exception_helper_checkbox_breaks_on_the_next_caught_throw() {
    use std::process::Command;
    use std::time::{Duration, Instant};
    use mink_runtime::debug::model::DebugSessionStage;

    let temp = TempDir::new("thrown");
    let workspace = temp.path().join("app");
    fs::create_dir_all(&workspace).unwrap();
    fs::write(
        workspace.join("App.csproj"),
        r#"<Project Sdk="Microsoft.NET.Sdk">
  <PropertyGroup>
    <OutputType>Exe</OutputType>
    <TargetFramework>net9.0</TargetFramework>
  </PropertyGroup>
</Project>
"#,
    )
    .unwrap();
    fs::write(
        workspace.join("NuGet.config"),
        "<configuration><packageSources><clear /></packageSources></configuration>",
    )
    .unwrap();
    // Unhandled without the `catch` file, caught with it.
    fs::write(
        workspace.join("Program.cs"),
        r#"using System;
using System.IO;

class Program {
    static void Main() {
        if (!File.Exists("catch")) throw new AggregateException("boom");
        try { throw new AggregateException("boom"); }
        catch (AggregateException) { }
        System.Threading.Thread.Sleep(30000);
    }
}
"#,
    )
    .unwrap();
    let build = Command::new("dotnet")
        .args(["build", "-c", "Debug", "--nologo", "-v:q"])
        .current_dir(&workspace)
        .env("DOTNET_CLI_TELEMETRY_OPTOUT", "1")
        .output()
        .expect("dotnet build");
    assert!(build.status.success(), "dotnet build failed: {build:?}");

    let tools = WorkspaceTools::new(
        workspace.to_string_lossy().into_owned(),
        temp.path().join("storage").to_string_lossy().into_owned(),
    );
    assert!(tools.grant());
    let repo_root = Path::new(env!("CARGO_MANIFEST_DIR")).join("../../..");
    let launch = || {
        let mut request =
            launch_request(&workspace.join("bin/Debug/net9.0/App.dll").to_string_lossy());
        request.project_path = workspace.join("App.csproj").to_string_lossy().into_owned();
        request.target_path = request.project_path.clone();
        request.working_dir = workspace.to_string_lossy().into_owned();
        request.bundled_debugger_dir = Some(
            repo_root
                .join("src/desktop/features/Resources/netcoredbg")
                .to_string_lossy()
                .into_owned(),
        );
        let result = tools.debug_launch(request);
        assert!(result.started, "launch failed: {}", result.message);
        result.session_id.expect("session id")
    };
    let paused = |session_id| {
        let deadline = Instant::now() + Duration::from_secs(15);
        loop {
            let snapshot = tools
                .debug_list_sessions()
                .into_iter()
                .find(|session| {
                    session.session_id == session_id && session.stage == DebugSessionStage::Paused
                });
            if snapshot.is_some() || Instant::now() >= deadline {
                break snapshot;
            }
            std::thread::sleep(Duration::from_millis(50));
        }
    };

    let first = launch();
    let snapshot = paused(first).expect("unhandled exception stop");
    let helper = tools
        .debug_get_exception_helper(first, snapshot.stop_generation)
        .expect("exception helper");
    // What the card's checkbox does.
    tools.debug_set_exception_rule(helper.exception_type.clone(), true, true);
    tools.debug_stop(first);

    fs::write(workspace.join("catch"), "").unwrap();
    let second = launch();
    let stopped = paused(second);
    tools.debug_stop(second);

    assert_eq!(helper.exception_type, "System.AggregateException");
    assert!(stopped.is_some(), "the caught throw did not stop");
}

#[test]
fn live_run_to_frame_loop_caller_stops_before_rest_of_line_with_jmc_external_frame() {
    let Some(framework) = live_dotnet_framework() else {
        eprintln!("skipping live run-to-frame test: dotnet is not available");
        return;
    };
    let Some(netcoredbg) = find_live_netcoredbg() else {
        eprintln!("skipping live run-to-frame test: netcoredbg is not available");
        return;
    };
    let temp = TempDir::new("run-to-frame-loop");
    let program_source = r#"using System;
using System.Linq;
using System.Threading;

class Program
{
    static void Main()
    {
        for (int i = 0; i < 1000; i++)
        {
            int after = -1;
            var text = string.Join(",", new[] { i }.Select(Greeter.Greet)); after = i;
            Console.WriteLine("AFTER:" + text + ":" + after);
            Thread.Sleep(50);
        }
    }
}
"#;
    let greeter_source = r#"static class Greeter
{
    public static string Greet(int value)
    {
        var label = "G" + value;
        return label;
    }
}
"#;
    let breakpoint_line = greeter_source
        .lines()
        .position(|line| line.contains("return label;"))
        .unwrap() as u32
        + 1;
    let caller_line = program_source
        .lines()
        .position(|line| line.contains("var text ="))
        .unwrap() as u32
        + 1;
    let (project, program) = build_live_app(
        &temp,
        &framework,
        "App",
        &[("Program.cs", program_source), ("Greeter.cs", greeter_source)],
    );
    let workspace = project.parent().unwrap();

    let tools = WorkspaceTools::new(
        workspace.to_string_lossy().into_owned(),
        temp.path().join("storage").to_string_lossy().into_owned(),
    );
    assert!(tools.grant());
    let greeter_path = mink_runtime::debug::breakpoints::canonicalize_or_normalize(
        &workspace.join("Greeter.cs").to_string_lossy(),
    );
    tools.debug_upsert_source_breakpoint(SourceBreakpointSpec {
        id: None,
        canonical_path: greeter_path,
        requested_line: breakpoint_line,
        enabled: true,
        condition: None,
        hit_count_operator: None,
        hit_count_value: None,
    }, None);
    let launch = tools.debug_launch(live_launch_request(
        &project,
        &program,
        &netcoredbg,
        &framework,
    ));
    assert!(launch.started, "launch failed: {}", launch.message);
    let session_id = launch.session_id.expect("session id");
    let initial = wait_for_live_session(&tools, session_id, Duration::from_secs(20), |snapshot| {
        snapshot.stage == DebugSessionStage::Paused
            && snapshot.stop_reason == Some(DebugStopReason::Breakpoint)
            && snapshot.current_line == Some(breakpoint_line)
    });
    let thread_id = initial.active_thread_id.expect("active thread");

    let frames = tools.debug_get_call_stack(
        session_id,
        initial.stop_generation,
        thread_id,
        true,
        false,
    );
    let main_index = frames
        .iter()
        .position(|frame| frame.method_signature.contains("Main"))
        .unwrap_or_else(|| panic!("missing caller frame in {frames:#?}"));
    let external_between = frames[1..main_index].iter().any(|frame| {
        frame.is_external_code
            && frame.method_signature == "[External Code]"
            && frame.collapsed_frame_count > 0
    });
    assert!(
        external_between,
        "expected folded external frame between Greet and Main, got {frames:#?}"
    );
    let main_frame = &frames[main_index];
    assert!(
        main_frame
            .source_file
            .as_deref()
            .is_some_and(|path| path.ends_with("Program.cs")),
        "{frames:#?}"
    );
    assert_eq!(main_frame.source_line, Some(caller_line), "{frames:#?}");
    let initial_i = live_variable_value(
        &tools,
        session_id,
        initial.stop_generation,
        main_frame.frame_id,
        "i",
    );
    let initial_after = live_variable_value(
        &tools,
        session_id,
        initial.stop_generation,
        main_frame.frame_id,
        "after",
    );
    assert_eq!(initial_after, "-1");

    let started = tools.debug_run_to_frame(session_id, main_frame.frame_id);
    assert!(started.started, "run_to_frame failed: {}", started.message);
    let stopped = wait_for_live_session(&tools, session_id, Duration::from_secs(10), |snapshot| {
        snapshot.stage == DebugSessionStage::Paused
            && snapshot.stop_reason == Some(DebugStopReason::RunToCursor)
            && snapshot.stop_generation > initial.stop_generation
    });
    assert_eq!(stopped.current_line, Some(caller_line), "{stopped:?}");
    assert!(
        stopped
            .current_file
            .as_deref()
            .is_some_and(|path| path.ends_with("Program.cs")),
        "{stopped:?}"
    );
    let final_frames = tools.debug_get_call_stack(
        session_id,
        stopped.stop_generation,
        stopped.active_thread_id.unwrap_or(thread_id),
        true,
        false,
    );
    let top = final_frames.first().expect("caller top frame");
    assert!(top.method_signature.contains("Main"), "{final_frames:#?}");
    assert_eq!(top.source_line, Some(caller_line), "{final_frames:#?}");
    let final_i = live_variable_value(
        &tools,
        session_id,
        stopped.stop_generation,
        top.frame_id,
        "i",
    );
    let final_after = live_variable_value(
        &tools,
        session_id,
        stopped.stop_generation,
        top.frame_id,
        "after",
    );
    assert_eq!(final_i, initial_i, "loop counter advanced past the caller frame");
    assert_eq!(
        final_after, initial_after,
        "the rest of the caller line ran before stopping"
    );

    tools.debug_stop(session_id);
    let _ = wait_for_live_session(&tools, session_id, Duration::from_secs(5), |snapshot| {
        snapshot.stage == DebugSessionStage::Exited
    });
    tools.close();
}

#[test]
fn live_run_to_frame_recursive_caller_stops_at_selected_depth() {
    let Some(framework) = live_dotnet_framework() else {
        eprintln!("skipping live recursive run-to-frame test: dotnet is not available");
        return;
    };
    let Some(netcoredbg) = find_live_netcoredbg() else {
        eprintln!("skipping live recursive run-to-frame test: netcoredbg is not available");
        return;
    };
    let temp = TempDir::new("run-to-frame-recursion");
    let program_source = r#"using System;
using System.Threading;

class Program
{
    static int Rec(int n)
    {
        if (n == 0)
        {
            return 0;
        }
        int value = Rec(n - 1);
        int sum = value + n;
        return sum;
    }

    static void Main()
    {
        var result = Rec(3);
        Console.WriteLine("RESULT:" + result);
        Thread.Sleep(100);
    }
}
"#;
    let breakpoint_line = program_source
        .lines()
        .position(|line| line.contains("return 0;"))
        .unwrap() as u32
        + 1;
    let call_line = program_source
        .lines()
        .position(|line| line.contains("int value = Rec(n - 1);"))
        .unwrap() as u32
        + 1;
    let (project, program) = build_live_app(
        &temp,
        &framework,
        "App",
        &[("Program.cs", program_source)],
    );
    let workspace = project.parent().unwrap();
    let tools = WorkspaceTools::new(
        workspace.to_string_lossy().into_owned(),
        temp.path().join("storage").to_string_lossy().into_owned(),
    );
    assert!(tools.grant());
    let program_path = mink_runtime::debug::breakpoints::canonicalize_or_normalize(
        &workspace.join("Program.cs").to_string_lossy(),
    );
    tools.debug_upsert_source_breakpoint(SourceBreakpointSpec {
        id: None,
        canonical_path: program_path,
        requested_line: breakpoint_line,
        enabled: true,
        condition: None,
        hit_count_operator: None,
        hit_count_value: None,
    }, None);
    let launch = tools.debug_launch(live_launch_request(
        &project,
        &program,
        &netcoredbg,
        &framework,
    ));
    assert!(launch.started, "launch failed: {}", launch.message);
    let session_id = launch.session_id.expect("session id");
    let initial = wait_for_live_session(&tools, session_id, Duration::from_secs(20), |snapshot| {
        snapshot.stage == DebugSessionStage::Paused
            && snapshot.stop_reason == Some(DebugStopReason::Breakpoint)
            && snapshot.current_line == Some(breakpoint_line)
    });
    let thread_id = initial.active_thread_id.expect("active thread");
    let frames = tools.debug_get_call_stack(
        session_id,
        initial.stop_generation,
        thread_id,
        true,
        false,
    );
    let rec_indices: Vec<usize> = frames
        .iter()
        .enumerate()
        .filter_map(|(index, frame)| frame.method_signature.contains("Rec(").then_some(index))
        .collect();
    assert!(
        rec_indices.len() >= 4,
        "expected four Rec frames in {frames:#?}"
    );
    assert_eq!(rec_indices[0], 0, "{frames:#?}");
    let targets = [(rec_indices[1], "1"), (rec_indices[2], "2"), (rec_indices[3], "3")];
    for (index, expected_n) in targets {
        assert_eq!(
            live_variable_value(
                &tools,
                session_id,
                initial.stop_generation,
                frames[index].frame_id,
                "n",
            ),
            expected_n,
            "{frames:#?}"
        );
    }
    let target = &frames[rec_indices[2]];
    assert_eq!(target.source_line, Some(call_line), "{frames:#?}");

    let started = tools.debug_run_to_frame(session_id, target.frame_id);
    assert!(started.started, "run_to_frame failed: {}", started.message);
    let stopped = wait_for_live_session(&tools, session_id, Duration::from_secs(10), |snapshot| {
        snapshot.stage == DebugSessionStage::Paused
            && snapshot.stop_reason == Some(DebugStopReason::RunToCursor)
            && snapshot.stop_generation > initial.stop_generation
    });
    let final_frames = tools.debug_get_call_stack(
        session_id,
        stopped.stop_generation,
        stopped.active_thread_id.unwrap_or(thread_id),
        true,
        false,
    );
    assert_eq!(
        final_frames.len(),
        frames.len() - 2,
        "should step out exactly to the selected recursive depth: {final_frames:#?}"
    );
    let top = final_frames.first().expect("recursive caller frame");
    assert!(top.method_signature.contains("Rec("), "{final_frames:#?}");
    assert_eq!(top.source_line, Some(call_line), "{final_frames:#?}");
    assert_eq!(
        live_variable_value(
            &tools,
            session_id,
            stopped.stop_generation,
            top.frame_id,
            "n",
        ),
        "2",
        "must stop in Rec(2), not the same-named Rec(1) or outer Rec(3): {final_frames:#?}"
    );

    tools.debug_stop(session_id);
    let _ = wait_for_live_session(&tools, session_id, Duration::from_secs(5), |snapshot| {
        snapshot.stage == DebugSessionStage::Exited
    });
    tools.close();
}

// #1126: the saved snapshot of a Break All stop in library code keeps the
// user's line and locals.
#[test]
fn live_snapshot_of_a_break_in_library_code_keeps_the_user_line_and_locals() {
    let Some(framework) = live_dotnet_framework() else {
        eprintln!("skipping live library snapshot test: dotnet is not available");
        return;
    };
    let Some(netcoredbg) = find_live_netcoredbg() else {
        eprintln!("skipping live library snapshot test: netcoredbg is not available");
        return;
    };
    let temp = TempDir::new("library-snapshot");
    let program_source = r#"using System;
using System.Threading;

var answer = 42;
Console.WriteLine("ready");
Thread.Sleep(60000);
Console.WriteLine(answer);
"#;
    let sleep_line = program_source
        .lines()
        .position(|line| line.contains("Thread.Sleep"))
        .unwrap() as u32
        + 1;
    let (project, program) = build_live_app(
        &temp,
        &framework,
        "App",
        &[("Program.cs", program_source)],
    );
    let tools = WorkspaceTools::new(
        project.parent().unwrap().to_string_lossy().into_owned(),
        temp.path().join("storage").to_string_lossy().into_owned(),
    );
    assert!(tools.grant());
    let launch = tools.debug_launch(live_launch_request(
        &project,
        &program,
        &netcoredbg,
        &framework,
    ));
    assert!(launch.started, "launch failed: {}", launch.message);
    let session_id = launch.session_id.expect("session id");
    let deadline = Instant::now() + Duration::from_secs(20);
    while !tools
        .debug_query_console(session_id, Vec::new(), None)
        .iter()
        .any(|entry| entry.message.contains("ready"))
    {
        assert!(Instant::now() < deadline, "the app did not start");
        std::thread::sleep(Duration::from_millis(25));
    }
    std::thread::sleep(Duration::from_millis(300));
    tools.debug_pause(session_id);
    wait_for_live_session(&tools, session_id, Duration::from_secs(10), |snapshot| {
        snapshot.stage == DebugSessionStage::Paused
    });
    // The snapshot is captured on its own thread.
    let deadline = Instant::now() + Duration::from_secs(10);
    let snapshot = loop {
        if let Some(snapshot) = tools.debug_list_historical_snapshots(session_id).pop() {
            break snapshot;
        }
        assert!(Instant::now() < deadline, "no snapshot was saved");
        std::thread::sleep(Duration::from_millis(25));
    };
    assert_eq!(snapshot.source_line, Some(sleep_line), "{snapshot:?}");
    assert!(
        snapshot
            .locals
            .iter()
            .any(|local| local.name == "answer" && local.value == "42"),
        "{snapshot:?}"
    );
    tools.debug_stop(session_id);
}

// #1110: Break All usually stops inside runtime code, where there is no line to step.
#[test]
fn live_step_after_break_all_in_library_code_reaches_the_next_user_line() {
    let Some(framework) = live_dotnet_framework() else {
        eprintln!("skipping live library step test: dotnet is not available");
        return;
    };
    let Some(netcoredbg) = find_live_netcoredbg() else {
        eprintln!("skipping live library step test: netcoredbg is not available");
        return;
    };
    let temp = TempDir::new("step-from-library");
    let program_source = r#"using System;
using System.Threading;
using System.Threading.Tasks;

Console.WriteLine("ready");
Thread.Sleep(3000);
Console.WriteLine("slept");
await Task.Delay(60000);
"#;
    let line_of = |needle: &str| {
        program_source
            .lines()
            .position(|line| line.contains(needle))
            .unwrap() as u32
            + 1
    };
    let (project, program) = build_live_app(
        &temp,
        &framework,
        "App",
        &[("Program.cs", program_source)],
    );
    let tools = WorkspaceTools::new(
        project.parent().unwrap().to_string_lossy().into_owned(),
        temp.path().join("storage").to_string_lossy().into_owned(),
    );
    assert!(tools.grant());
    let launch = tools.debug_launch(live_launch_request(
        &project,
        &program,
        &netcoredbg,
        &framework,
    ));
    assert!(launch.started, "launch failed: {}", launch.message);
    let session_id = launch.session_id.expect("session id");
    let printed = |text: &str| {
        let deadline = Instant::now() + Duration::from_secs(20);
        while !tools
            .debug_query_console(session_id, Vec::new(), None)
            .iter()
            .any(|entry| entry.message.contains(text))
        {
            assert!(Instant::now() < deadline, "no console line {text:?}");
            std::thread::sleep(Duration::from_millis(25));
        }
    };
    let break_all = || {
        std::thread::sleep(Duration::from_millis(300));
        tools.debug_pause(session_id);
        wait_for_live_session(&tools, session_id, Duration::from_secs(10), |snapshot| {
            snapshot.stage == DebugSessionStage::Paused
        })
    };

    printed("ready");
    let paused = break_all();
    tools.debug_step_over(session_id);
    let stepped = wait_for_live_session(&tools, session_id, Duration::from_secs(20), |snapshot| {
        snapshot.stage == DebugSessionStage::Paused
            && snapshot.stop_generation > paused.stop_generation
    });
    assert_eq!(stepped.stop_reason, Some(DebugStopReason::Step), "{stepped:?}");
    assert_eq!(
        stepped.current_line,
        Some(line_of("\"slept\"")),
        "{stepped:?}"
    );

    // Awaiting, no thread runs the user's code: the refusal must be explained.
    tools.debug_continue(session_id);
    printed("slept");
    break_all();
    tools.debug_step_over(session_id);
    printed("Step Over did not run.");

    tools.debug_stop(session_id);
    let _ = wait_for_live_session(&tools, session_id, Duration::from_secs(5), |snapshot| {
        snapshot.stage == DebugSessionStage::Exited
    });
    tools.close();
}
