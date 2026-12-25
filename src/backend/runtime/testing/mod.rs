//! Test Explorer backend: multi-target discovery, cached results, controlled
//! automatic discovery, exact/group/rerun execution, live typed events, and
//! project-scoped declaration resolution (#107–#114).

use std::collections::{BTreeMap, HashMap};
use std::fs::{self, OpenOptions};
use std::io::Write;
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::{Arc, LazyLock, Mutex};
use std::process::{Child, Command, Stdio};
use std::time::{SystemTime, UNIX_EPOCH};

use serde_json::{Value, json};

use crate::events::Event;
use crate::tools::{Inner, lock};

pub mod discovery;
pub mod model;
pub mod runner;
pub mod source;

pub use model::*;

use discovery::ActiveDiscovery;
use runner::TestingRun;

const CACHE_FILE_NAME: &str = "test-explorer-cache.json";

static CACHE_TMP_COUNTER: LazyLock<AtomicU64> = LazyLock::new(|| AtomicU64::new(0));

pub(crate) struct TestingState {
    pub(crate) workspace_path: String,
    pub(crate) storage_dir: PathBuf,
    pub(crate) snapshot: TestDiscoverySnapshot,
    pub(crate) latest_results: HashMap<String, TestCaseResult>,
    pub(crate) active_discovery: Option<Arc<ActiveDiscovery>>,
    pub(crate) active_runs: BTreeMap<u64, Arc<TestingRun>>,
    pub(crate) run_snapshots: BTreeMap<u64, TestRunSnapshot>,
    pub(crate) automatic_keys: Option<Vec<String>>,
}

impl TestingState {
    pub(crate) fn new(workspace_path: String, storage_dir: PathBuf) -> Self {
        let snapshot = TestDiscoverySnapshot {
            workspace_path: workspace_path.clone(),
            discovery_id: 0,
            state: TestDiscoveryState::Idle,
            is_stale: false,
            is_unverified_cache: false,
            is_automatic: false,
            completed_targets: 0,
            total_targets: 0,
            executed_count: 0,
            current_project: None,
            tests: Vec::new(),
            last_succeeded_timestamp_ms: None,
            cached_timestamp_ms: None,
            error_message: None,
            required_runtime: None,
            detected_runtime: None,
            target_statuses: Vec::new(),
            cached_results: Vec::new(),
        };
        Self {
            workspace_path,
            storage_dir,
            snapshot,
            latest_results: HashMap::new(),
            active_discovery: None,
            active_runs: BTreeMap::new(),
            run_snapshots: BTreeMap::new(),
            automatic_keys: None,
        }
    }
}

pub(crate) fn now_ms() -> u64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|duration| duration.as_millis() as u64)
        .unwrap_or(0)
}

/// Records a latest result only when its run id is not older than the current
/// latest result for that test. Returns `true` when the value was accepted.
pub(crate) fn record_latest_result(
    state: &mut TestingState,
    result: TestCaseResult,
) -> bool {
    match state.latest_results.get(&result.test_id) {
        Some(existing) if existing.run_id > result.run_id => false,
        _ => {
            state.latest_results.insert(result.test_id.clone(), result);
            true
        }
    }
}

pub(crate) fn sorted_latest_results(state: &TestingState) -> Vec<TestCaseResult> {
    let mut results: Vec<TestCaseResult> = state.latest_results.values().cloned().collect();
    results.sort_by(|a, b| a.test_id.cmp(&b.test_id));
    results
}

pub(crate) fn cache_path(storage_dir: &Path) -> PathBuf {
    storage_dir.join(CACHE_FILE_NAME)
}

fn read_cache_root(storage_dir: &Path) -> Value {
    fs::read_to_string(cache_path(storage_dir))
        .ok()
        .and_then(|text| serde_json::from_str::<Value>(&text).ok())
        .unwrap_or_else(|| json!({}))
}

/// Writes the last successful discovery tests and latest outcomes for this
/// workspace into `<storage_dir>/test-explorer-cache.json`.
pub(crate) fn write_cache(state: &TestingState) {
    let mut root = read_cache_root(&state.storage_dir);
    let Some(object) = root.as_object_mut() else {
        return;
    };
    let mut results = sorted_latest_results(state);
    // Keep cached results tied to the last successful test list.
    results.retain(|result| state.snapshot.tests.iter().any(|test| test.id == result.test_id));
    let entry = json!({
        "timestamp_ms": now_ms(),
        "last_succeeded_timestamp_ms": state.snapshot.last_succeeded_timestamp_ms,
        "tests": state.snapshot.tests.iter().map(identity_to_json).collect::<Vec<_>>(),
        "target_statuses": state.snapshot.target_statuses.iter().map(target_status_to_json).collect::<Vec<_>>(),
        "results": results.iter().map(result_to_json).collect::<Vec<_>>(),
    });
    object.insert(state.workspace_path.clone(), entry);
    let content = match serde_json::to_string_pretty(&root) {
        Ok(content) => content,
        Err(_) => return,
    };
    if fs::create_dir_all(&state.storage_dir).is_err() {
        return;
    }
    let file = cache_path(&state.storage_dir);
    let nanos = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|duration| duration.as_nanos())
        .unwrap_or(0);
    let counter = CACHE_TMP_COUNTER.fetch_add(1, Ordering::Relaxed);
    let tmp = state.storage_dir.join(format!(
        ".{CACHE_FILE_NAME}.{}.{counter}.{nanos}.tmp",
        std::process::id()
    ));
    let write_result = (|| -> std::io::Result<()> {
        let mut handle = OpenOptions::new().write(true).create_new(true).open(&tmp)?;
        handle.write_all(content.as_bytes())?;
        handle.flush()?;
        Ok(())
    })();
    if write_result.is_err() {
        let _ = fs::remove_file(&tmp);
        return;
    }
    if fs::rename(&tmp, &file).is_err() {
        let _ = fs::remove_file(&tmp);
    }
}

pub(crate) struct CachedDiscovery {
    pub timestamp_ms: u64,
    pub last_succeeded_timestamp_ms: Option<u64>,
    pub tests: Vec<TestCaseIdentity>,
    pub target_statuses: Vec<TestTargetStatus>,
    pub results: Vec<TestCaseResult>,
}

pub(crate) fn read_cache(state: &TestingState) -> Option<CachedDiscovery> {
    let root = read_cache_root(&state.storage_dir);
    let entry = root.get(&state.workspace_path)?;
    let timestamp_ms = entry
        .get("timestamp_ms")
        .and_then(Value::as_u64)
        .unwrap_or(0);
    let last_succeeded_timestamp_ms = entry
        .get("last_succeeded_timestamp_ms")
        .and_then(Value::as_u64)
        .or(Some(timestamp_ms));
    let tests = entry
        .get("tests")
        .and_then(Value::as_array)
        .map(|items| items.iter().filter_map(identity_from_json).collect())
        .unwrap_or_default();
    let target_statuses = entry
        .get("target_statuses")
        .and_then(Value::as_array)
        .map(|items| items.iter().filter_map(target_status_from_json).collect())
        .unwrap_or_default();
    let results = entry
        .get("results")
        .and_then(Value::as_array)
        .map(|items| items.iter().filter_map(result_from_json).collect())
        .unwrap_or_default();
    Some(CachedDiscovery {
        timestamp_ms,
        last_succeeded_timestamp_ms,
        tests,
        target_statuses,
        results,
    })
}

fn identity_to_json(test: &TestCaseIdentity) -> Value {
    json!({
        "id": test.id,
        "project_path": test.project_path,
        "project_name": test.project_name,
        "framework": test.framework,
        "runner": test.runner.as_str(),
        "fully_qualified_name": test.fully_qualified_name,
        "display_name": test.display_name,
        "is_parameterized": test.is_parameterized,
        "method_name": test.method_name,
        "class_name": test.class_name,
        "parameter_group_key": test.parameter_group_key,
        "source_file": test.source_file,
        "source_line": test.source_line,
    })
}

fn identity_from_json(value: &Value) -> Option<TestCaseIdentity> {
    Some(TestCaseIdentity {
        id: value.get("id")?.as_str()?.to_string(),
        project_path: value.get("project_path")?.as_str()?.to_string(),
        project_name: value
            .get("project_name")
            .and_then(Value::as_str)
            .unwrap_or("")
            .to_string(),
        framework: value
            .get("framework")
            .and_then(Value::as_str)
            .unwrap_or("")
            .to_string(),
        runner: parse_runner(value.get("runner").and_then(Value::as_str).unwrap_or("unknown")),
        fully_qualified_name: value.get("fully_qualified_name")?.as_str()?.to_string(),
        display_name: value.get("display_name")?.as_str()?.to_string(),
        is_parameterized: value
            .get("is_parameterized")
            .and_then(Value::as_bool)
            .unwrap_or(false),
        method_name: value
            .get("method_name")
            .and_then(Value::as_str)
            .unwrap_or("")
            .to_string(),
        class_name: value
            .get("class_name")
            .and_then(Value::as_str)
            .unwrap_or("")
            .to_string(),
        parameter_group_key: value
            .get("parameter_group_key")
            .and_then(Value::as_str)
            .unwrap_or("")
            .to_string(),
        source_file: value
            .get("source_file")
            .and_then(Value::as_str)
            .map(str::to_string),
        source_line: value
            .get("source_line")
            .and_then(Value::as_u64)
            .map(|line| line as u32),
    })
}

fn target_status_to_json(status: &TestTargetStatus) -> Value {
    json!({
        "project_path": status.project_path,
        "project_name": status.project_name,
        "framework": status.framework,
        "state": target_state_str(&status.state),
        "test_count": status.test_count,
        "error_message": status.error_message,
    })
}

fn target_status_from_json(value: &Value) -> Option<TestTargetStatus> {
    Some(TestTargetStatus {
        project_path: value.get("project_path")?.as_str()?.to_string(),
        project_name: value
            .get("project_name")
            .and_then(Value::as_str)
            .unwrap_or("")
            .to_string(),
        framework: value
            .get("framework")
            .and_then(Value::as_str)
            .unwrap_or("")
            .to_string(),
        state: parse_target_state(
            value
                .get("state")
                .and_then(Value::as_str)
                .unwrap_or("Pending"),
        ),
        test_count: value
            .get("test_count")
            .and_then(Value::as_u64)
            .unwrap_or(0) as u32,
        error_message: value
            .get("error_message")
            .and_then(Value::as_str)
            .map(str::to_string),
    })
}

fn result_to_json(result: &TestCaseResult) -> Value {
    json!({
        "workspace_path": result.workspace_path,
        "run_id": result.run_id,
        "test_id": result.test_id,
        "project_path": result.project_path,
        "project_name": result.project_name,
        "framework": result.framework,
        "runner": result.runner.as_str(),
        "fully_qualified_name": result.fully_qualified_name,
        "display_name": result.display_name,
        "class_name": result.class_name,
        "method_name": result.method_name,
        "outcome": outcome_str(&result.outcome),
        "duration_ms": result.duration_ms,
        "error_message": result.error_message,
        "expected": result.expected,
        "actual": result.actual,
        "stdout": result.stdout,
        "stderr": result.stderr,
        "skip_reason": result.skip_reason,
        "stack_frames": result.stack_frames.iter().map(|frame| json!({
            "file_path": frame.file_path,
            "file_name": frame.file_name,
            "line": frame.line,
            "symbol": frame.symbol,
        })).collect::<Vec<_>>(),
        "timestamp_ms": result.timestamp_ms,
    })
}

fn result_from_json(value: &Value) -> Option<TestCaseResult> {
    let stack_frames = value
        .get("stack_frames")
        .and_then(Value::as_array)
        .map(|items| {
            items
                .iter()
                .filter_map(|frame| {
                    Some(TestStackFrame {
                        file_path: frame
                            .get("file_path")
                            .and_then(Value::as_str)
                            .map(str::to_string),
                        file_name: frame
                            .get("file_name")
                            .and_then(Value::as_str)
                            .map(str::to_string),
                        line: frame
                            .get("line")
                            .and_then(Value::as_u64)
                            .map(|line| line as u32),
                        symbol: frame
                            .get("symbol")
                            .and_then(Value::as_str)
                            .unwrap_or("")
                            .to_string(),
                    })
                })
                .collect()
        })
        .unwrap_or_default();
    Some(TestCaseResult {
        workspace_path: value
            .get("workspace_path")
            .and_then(Value::as_str)
            .unwrap_or("")
            .to_string(),
        run_id: value.get("run_id").and_then(Value::as_u64).unwrap_or(0),
        test_id: value.get("test_id")?.as_str()?.to_string(),
        project_path: value
            .get("project_path")
            .and_then(Value::as_str)
            .unwrap_or("")
            .to_string(),
        project_name: value
            .get("project_name")
            .and_then(Value::as_str)
            .unwrap_or("")
            .to_string(),
        framework: value
            .get("framework")
            .and_then(Value::as_str)
            .unwrap_or("")
            .to_string(),
        runner: parse_runner(value.get("runner").and_then(Value::as_str).unwrap_or("unknown")),
        fully_qualified_name: value
            .get("fully_qualified_name")
            .and_then(Value::as_str)
            .unwrap_or("")
            .to_string(),
        display_name: value
            .get("display_name")
            .and_then(Value::as_str)
            .unwrap_or("")
            .to_string(),
        class_name: value
            .get("class_name")
            .and_then(Value::as_str)
            .unwrap_or("")
            .to_string(),
        method_name: value
            .get("method_name")
            .and_then(Value::as_str)
            .unwrap_or("")
            .to_string(),
        outcome: parse_outcome(value.get("outcome").and_then(Value::as_str).unwrap_or("NotRun")),
        duration_ms: value.get("duration_ms").and_then(Value::as_u64),
        error_message: value
            .get("error_message")
            .and_then(Value::as_str)
            .map(str::to_string),
        expected: value.get("expected").and_then(Value::as_str).map(str::to_string),
        actual: value.get("actual").and_then(Value::as_str).map(str::to_string),
        stdout: value.get("stdout").and_then(Value::as_str).map(str::to_string),
        stderr: value.get("stderr").and_then(Value::as_str).map(str::to_string),
        skip_reason: value
            .get("skip_reason")
            .and_then(Value::as_str)
            .map(str::to_string),
        stack_frames,
        timestamp_ms: value
            .get("timestamp_ms")
            .and_then(Value::as_u64)
            .unwrap_or(0),
    })
}

fn parse_runner(value: &str) -> TestRunnerKind {
    match value.trim().to_ascii_lowercase().as_str() {
        "xunit" => TestRunnerKind::XUnit,
        "nunit" => TestRunnerKind::NUnit,
        "mstest" => TestRunnerKind::MsTest,
        _ => TestRunnerKind::Unknown,
    }
}

fn outcome_str(outcome: &TestOutcomeKind) -> &'static str {
    match outcome {
        TestOutcomeKind::NotRun => "NotRun",
        TestOutcomeKind::Queued => "Queued",
        TestOutcomeKind::Running => "Running",
        TestOutcomeKind::Passed => "Passed",
        TestOutcomeKind::Failed => "Failed",
        TestOutcomeKind::Skipped => "Skipped",
    }
}

fn parse_outcome(value: &str) -> TestOutcomeKind {
    match value {
        "Queued" => TestOutcomeKind::Queued,
        "Running" => TestOutcomeKind::Running,
        "Passed" => TestOutcomeKind::Passed,
        "Failed" => TestOutcomeKind::Failed,
        "Skipped" => TestOutcomeKind::Skipped,
        _ => TestOutcomeKind::NotRun,
    }
}

fn target_state_str(state: &TestTargetRefreshState) -> &'static str {
    match state {
        TestTargetRefreshState::Pending => "Pending",
        TestTargetRefreshState::Refreshed => "Refreshed",
        TestTargetRefreshState::NoTests => "NoTests",
        TestTargetRefreshState::NotRefreshed => "NotRefreshed",
        TestTargetRefreshState::MissingRuntime => "MissingRuntime",
        TestTargetRefreshState::Failed => "Failed",
    }
}

fn parse_target_state(value: &str) -> TestTargetRefreshState {
    match value {
        "Refreshed" => TestTargetRefreshState::Refreshed,
        "NoTests" => TestTargetRefreshState::NoTests,
        "NotRefreshed" => TestTargetRefreshState::NotRefreshed,
        "MissingRuntime" => TestTargetRefreshState::MissingRuntime,
        "Failed" => TestTargetRefreshState::Failed,
        _ => TestTargetRefreshState::Pending,
    }
}

pub(crate) struct TestingShutdown {
    pub(crate) pgids: Vec<i32>,
    pub(crate) events: Vec<Event>,
    pub(crate) interrupted: Vec<String>,
}

/// Cancels all active testing processes/state while holding the workspace
/// inner lock; returned process groups and events are finalized after unlock.
pub(crate) fn shutdown_locked(inner: &mut Inner, reason_suffix: &str) -> TestingShutdown {
    let mut pgids = Vec::new();
    let mut events = Vec::new();
    let mut interrupted = Vec::new();
    let (discovery_pgids, discovery_events, mut discovery_interrupted) =
        discovery::shutdown_locked(inner, reason_suffix);
    pgids.extend(discovery_pgids);
    events.extend(discovery_events);
    interrupted.append(&mut discovery_interrupted);
    let (run_pgids, run_events, mut run_interrupted) =
        runner::shutdown_locked(inner, reason_suffix);
    pgids.extend(run_pgids);
    events.extend(run_events);
    interrupted.append(&mut run_interrupted);
    TestingShutdown {
        pgids,
        events,
        interrupted,
    }
}

pub(crate) fn finish_shutdown(shutdown: TestingShutdown) {
    for pgid in shutdown.pgids {
        crate::tools::notify_process_group(pgid, crate::tools::SIGKILL);
        crate::tools::wait_group_gone(pgid, std::time::Duration::from_millis(300));
    }
    for event in shutdown.events {
        crate::events::dispatch(event);
    }
}

pub(crate) fn spawn_group(command: &mut Command) -> std::io::Result<Child> {
    command.stdin(Stdio::null());
    #[cfg(unix)]
    {
        use std::os::unix::process::CommandExt;
        command.process_group(0);
        // Dispatch workers can mask SIGCHLD; MSBuild/testhost need it unblocked.
        unsafe {
            command.pre_exec(|| {
                let mut signals = std::mem::zeroed();
                libc::sigemptyset(&mut signals);
                libc::sigaddset(&mut signals, libc::SIGCHLD);
                if libc::sigprocmask(libc::SIG_UNBLOCK, &signals, std::ptr::null_mut()) != 0 {
                    return Err(std::io::Error::last_os_error());
                }
                Ok(())
            });
        }
    }
    command.spawn()
}

pub(crate) fn _lock_guard<T>(mutex: &Mutex<T>) -> std::sync::MutexGuard<'_, T> {
    lock(mutex)
}
