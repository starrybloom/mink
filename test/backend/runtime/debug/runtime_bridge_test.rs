//! WorkspaceTools debug bridge: trust gates, breakpoint/exception persistence,
//! watches/pinned DataTips, console/history/diagnostics defaults, and shutdown.

use std::env;
use std::fs;
use std::os::unix::fs::PermissionsExt;
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicU64, Ordering};

use mink_runtime::debug::model::{
    DebugAttachRequest, DebugConsoleCategory, DebugEnvVar, DebugLaunchRequest,
    DebugStopReason, ExceptionCapabilities, FunctionBreakpointSpec, SourceBreakpointSpec,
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

    let toggled = tools.debug_toggle_source_breakpoint(canonical_source.clone(), 1);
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
    });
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
    assert!(custom.iter().any(|rule| rule.exception_type == "MyApp.CustomError" && rule.is_custom));
    let removed = tools.debug_remove_custom_exception_rule("MyApp.CustomError".to_string());
    assert!(!removed.iter().any(|rule| rule.exception_type == "MyApp.CustomError"));
    let restored = tools.debug_restore_default_exception_rules();
    assert!(restored
        .iter()
        .all(|rule| !rule.break_when_thrown && !rule.is_custom));
    let capabilities: ExceptionCapabilities = tools.debug_exception_capabilities(None);
    assert!(!capabilities.supports_thrown);
    assert!(!capabilities.explanation.trim().is_empty());

    let watches = tools.debug_add_watch("total".to_string());
    assert_eq!(watches.len(), 1);
    let watch_id = watches[0].id.clone();
    assert!(watches[0].is_stale);
    let renamed = tools.debug_update_watch(watch_id.clone(), "count".to_string());
    assert_eq!(renamed[0].expression, "count");
    assert_eq!(tools.debug_list_watches(None, None, None).len(), 1);
    assert!(tools.debug_remove_watch(watch_id).is_empty());
    assert!(tools.debug_clear_watches().is_empty());

    let pinned = tools.debug_pin_datatip(canonical_source.clone(), 1, "x".to_string());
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
            .debug_list_pinned_datatips(None, None, None, Some(canonical_source.clone()))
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
    let bp = tools.debug_toggle_source_breakpoint(canonical, breakpoint_line);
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
    request.hot_reload_enabled = true;
    request.diagnostic_tools_enabled = true;
    request.bundled_debugger_dir = Some(bundled_debugger.to_string_lossy().into_owned());
    request.bundled_hot_reload_dir = Some(bundled_hot_reload.to_string_lossy().into_owned());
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
    assert!(snapshot.hot_reload_supported, "hot reload should be supported: {snapshot:?}");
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
        .position(|entry| entry.seq == output.seq)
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
        .position(|entry| entry.seq == error.seq)
        .expect("returned error must be in the console batch");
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
        captured
            .iter()
            .any(|event| matches!(event, Event::DebugConsoleBatchAppended(_)))
    );
    assert!(
        captured
            .iter()
            .any(|event| matches!(event, Event::DebugTimelineBatchAppended(_)))
    );
}
