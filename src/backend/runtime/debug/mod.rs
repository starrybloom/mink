//! .NET debugger backend (#115–#126, #242, #248, #250–#252, #259, #490,
//! #819, #821–#824).
//!
//! Wave 0 provides the public UniFFI contracts, the bundled-first debugger and
//! Hot Reload resolver, and module skeletons for the debugger subsystems.
//! Wave 1.5 wires live DAP sessions to inspection, diagnostics, history,
//! console, timeline, and Hot Reload state.

use std::collections::{HashMap, HashSet};
use std::panic::{AssertUnwindSafe, catch_unwind};
use std::path::{Path, PathBuf};
use std::sync::{Arc, Mutex, MutexGuard};
use std::thread;

use crate::tools::Inner;

pub mod breakpoints;
mod cpu_source;
pub mod dap;
pub mod diagnostics_ipc;
pub mod events_timeline;
pub mod history;
pub mod hot_reload;
pub mod inspection;
pub mod memory_snapshot;
pub mod model;
pub mod processes;
pub mod profiler;
pub mod resolver;
pub mod session;

pub use model::*;

use breakpoints::{ExceptionSettingsStore, canonicalize_or_normalize};
use dap::{DapExceptionInfo, DapModuleEvent, DapOutputEvent, DapStackFrame};
use diagnostics_ipc::TelemetryCollector;
use events_timeline::EventsTimelineStore;
use history::{HistoricalSnapshotStore, PerfTipTracker, now_ms};
use hot_reload::{HotReloadSession, HotReloadSourceFile};
use inspection::{
    DebugConsoleStore, DapInspector, PinnedDataTipStore, RawDapEvaluateResult, RawDapExceptionInfo,
    RawDapScope, RawDapSetVariableResult, RawDapStackFrame, RawDapThread, RawDapVariable,
    VariableChangeTracker, VirtualVariableStore, WatchStore,
};
use memory_snapshot::MemorySnapshotManager;
use profiler::CpuProfiler;
use session::{DebugSession, DebugSessionManager, SessionLifecycleEvent};

fn lock<T>(mutex: &Mutex<T>) -> MutexGuard<'_, T> {
    mutex
        .lock()
        .unwrap_or_else(|poisoned| poisoned.into_inner())
}

// ---------------------------------------------------------------------------
// DapInspector adapter
// ---------------------------------------------------------------------------

/// Bridges a live [`DebugSession`] and its [`dap::DapClient`] to the
/// transport-agnostic [`DapInspector`] used by `inspection.rs`.
pub struct SessionDapInspector {
    session: Arc<DebugSession>,
}

impl SessionDapInspector {
    pub fn new(session: Arc<DebugSession>) -> Self {
        Self { session }
    }
}

impl DapInspector for SessionDapInspector {
    fn current_stop_generation(&self) -> u64 {
        self.session.stop_generation()
    }

    fn is_paused(&self) -> bool {
        self.session.stage() == DebugSessionStage::Paused
    }

    fn threads(&self) -> Result<Vec<RawDapThread>, String> {
        self.session
            .client()
            .threads()
            .map(|threads| {
                threads
                    .into_iter()
                    .map(|thread| RawDapThread {
                        id: thread.id,
                        name: thread.name,
                    })
                    .collect()
            })
            .map_err(|error| error.to_string())
    }

    fn stack_trace(
        &self,
        thread_id: i64,
        start_frame: u32,
        levels: u32,
    ) -> Result<Vec<RawDapStackFrame>, String> {
        let start = Some(start_frame as i64);
        let levels = if levels == 0 {
            None
        } else {
            Some(levels as i64)
        };
        self.session
            .client()
            .stack_trace(thread_id, start, levels)
            .map(|frames| frames.into_iter().map(raw_stack_frame).collect())
            .map_err(|error| error.to_string())
    }

    fn scopes(&self, frame_id: i64) -> Result<Vec<RawDapScope>, String> {
        self.session
            .client()
            .scopes(frame_id)
            .map(|scopes| {
                scopes
                    .into_iter()
                    .map(|scope| RawDapScope {
                        name: scope.name,
                        variables_reference: scope.variables_reference,
                        expensive: scope.expensive,
                    })
                    .collect()
            })
            .map_err(|error| error.to_string())
    }

    fn variables(
        &self,
        variables_reference: u64,
        start: Option<u32>,
        count: Option<u32>,
    ) -> Result<Vec<RawDapVariable>, String> {
        self.session
            .client()
            .variables(
                variables_reference,
                start.map(|value| value as i64),
                count.map(|value| value as i64),
            )
            .map(|variables| {
                variables
                    .into_iter()
                    .map(|variable| RawDapVariable {
                        name: variable.name,
                        value: variable.value,
                        type_name: variable.type_name,
                        evaluate_name: variable.evaluate_name,
                        variables_reference: variable.variables_reference,
                        named_variables: variable
                            .named_variables
                            .and_then(|value| u32::try_from(value).ok()),
                        indexed_variables: variable
                            .indexed_variables
                            .and_then(|value| u32::try_from(value).ok()),
                    })
                    .collect()
            })
            .map_err(|error| error.to_string())
    }

    fn set_variable(
        &self,
        variables_reference: u64,
        name: &str,
        value: &str,
    ) -> Result<RawDapSetVariableResult, String> {
        self.session
            .client()
            .set_variable(variables_reference, name, value)
            .map(|result| RawDapSetVariableResult {
                value: result.value,
                type_name: result.type_name,
                variables_reference: result
                    .variables_reference
                    .and_then(|value| u64::try_from(value).ok()),
            })
            .map_err(|error| error.to_string())
    }

    fn evaluate(
        &self,
        expression: &str,
        frame_id: Option<i64>,
        context: &str,
    ) -> Result<RawDapEvaluateResult, String> {
        self.session
            .client()
            .evaluate(expression, frame_id, Some(context))
            .map(|result| RawDapEvaluateResult {
                result: result.result,
                type_name: result.type_name,
                variables_reference: result.variables_reference,
                named_variables: result
                    .named_variables
                    .and_then(|value| u32::try_from(value).ok()),
                indexed_variables: result
                    .indexed_variables
                    .and_then(|value| u32::try_from(value).ok()),
            })
            .map_err(|error| error.to_string())
    }

    fn exception_info(&self, thread_id: i64) -> Result<Option<RawDapExceptionInfo>, String> {
        self.session
            .client()
            .exception_info(thread_id)
            .map(|info| info.map(raw_exception_info))
            .map_err(|error| error.to_string())
    }

    fn supports_set_variable(&self) -> bool {
        self.session.capabilities().supports_set_variable
    }
}

fn raw_stack_frame(frame: DapStackFrame) -> RawDapStackFrame {
    RawDapStackFrame {
        id: frame.id,
        name: frame.name,
        source_path: frame.source_path,
        source_line: frame.line,
        source_column: frame.column,
        module_name: None,
        presentation_hint: frame.presentation_hint,
    }
}

fn raw_exception_info(info: DapExceptionInfo) -> RawDapExceptionInfo {
    let details = &info.details;
    let field = |name: &str| {
        details
            .get(name)
            .and_then(serde_json::Value::as_str)
            .map(str::trim)
            .filter(|value| !value.is_empty())
            .map(str::to_string)
    };
    let type_name = field("typeName")
        .or_else(|| field("exceptionType"))
        .or_else(|| field("fullTypeName"))
        .or_else(|| Some(info.exception_id.clone()).filter(|id| id.contains('.')));
    let mut raw = RawDapExceptionInfo {
        break_mode: info.break_mode.clone().unwrap_or_default(),
        exception_id: info.exception_id.clone(),
        description: info.description.clone(),
        type_name,
        message: field("message").or(info.description),
        stack_trace: field("stackTrace"),
        inner_exception: parse_inner_exception(details.get("innerException")),
    };
    if raw.message.is_none() {
        raw.message = raw.description.clone();
    }
    raw
}

fn parse_inner_exception(value: Option<&serde_json::Value>) -> Option<Box<RawDapExceptionInfo>> {
    match value? {
        serde_json::Value::Array(items) => items
            .first()
            .and_then(parse_exception_detail),
        serde_json::Value::Object(_) => parse_exception_detail(value?),
        _ => None,
    }
}

fn parse_exception_detail(value: &serde_json::Value) -> Option<Box<RawDapExceptionInfo>> {
    if !value.is_object() {
        return None;
    }
    let field = |name: &str| {
        value
            .get(name)
            .and_then(serde_json::Value::as_str)
            .map(str::trim)
            .filter(|text| !text.is_empty())
            .map(str::to_string)
    };
    let type_name = field("typeName").or_else(|| field("exceptionType"));
    let exception_id = field("exceptionId")
        .or_else(|| type_name.clone())
        .unwrap_or_default();
    let description = field("description");
    Some(Box::new(RawDapExceptionInfo {
        break_mode: field("breakMode").unwrap_or_default(),
        exception_id,
        description: description.clone(),
        type_name,
        message: field("message").or(description),
        stack_trace: field("stackTrace"),
        inner_exception: parse_inner_exception(value.get("innerException")),
    }))
}

// ---------------------------------------------------------------------------
// Workspace-scoped debug state
// ---------------------------------------------------------------------------

fn new_shared<T>(value: T) -> Arc<Mutex<T>> {
    Arc::new(Mutex::new(value))
}

/// Workspace-scoped debugger state stored on [`Inner`].
#[derive(Clone)]
pub(crate) struct DebugState {
    pub(crate) workspace_path: String,
    #[allow(dead_code)]
    pub(crate) storage_dir: PathBuf,
    pub(crate) sessions: Arc<DebugSessionManager>,
    pub(crate) change_tracker: Arc<VariableChangeTracker>,
    pub(crate) virtual_variables: Arc<VirtualVariableStore>,
    pub(crate) watch_store: WatchStore,
    pub(crate) pinned_datatips: PinnedDataTipStore,
    pub(crate) console_store: Arc<Mutex<DebugConsoleStore>>,
    pub(crate) perftip_tracker: Arc<Mutex<PerfTipTracker>>,
    pub(crate) history_store: Arc<Mutex<HistoricalSnapshotStore>>,
    pub(crate) timeline_store: Arc<Mutex<EventsTimelineStore>>,
    pub(crate) telemetry: Arc<TelemetryCollector>,
    pub(crate) profiler: Arc<CpuProfiler>,
    pub(crate) memory_snapshots: Arc<Mutex<MemorySnapshotManager>>,
    pub(crate) hot_reload: Arc<HotReloadSession>,
    pub(crate) exception_settings: Arc<Mutex<ExceptionSettingsStore>>,
    snapshot_ids: Arc<Mutex<HashMap<u64, u64>>>,
    finished_sessions: Arc<Mutex<HashSet<u64>>>,
    telemetry_pids: Arc<Mutex<HashMap<u64, u32>>>,
}

impl DebugState {
    pub(crate) fn new(workspace_path: String, storage_dir: PathBuf) -> Self {
        let sessions = Arc::new(DebugSessionManager::new(&workspace_path, &storage_dir));
        let exception_settings = sessions.exception_settings();
        let state = Self {
            workspace_path,
            storage_dir: storage_dir.clone(),
            sessions,
            change_tracker: Arc::new(VariableChangeTracker::new()),
            virtual_variables: Arc::new(VirtualVariableStore::new()),
            watch_store: WatchStore::new(&storage_dir),
            pinned_datatips: PinnedDataTipStore::new(&storage_dir),
            console_store: new_shared(DebugConsoleStore::new()),
            perftip_tracker: new_shared(PerfTipTracker::new()),
            history_store: new_shared(HistoricalSnapshotStore::new()),
            timeline_store: new_shared(EventsTimelineStore::default()),
            telemetry: Arc::new(TelemetryCollector::new()),
            profiler: Arc::new(CpuProfiler::new()),
            memory_snapshots: new_shared(MemorySnapshotManager::new()),
            hot_reload: Arc::new(HotReloadSession::new()),
            exception_settings,
            snapshot_ids: new_shared(HashMap::new()),
            finished_sessions: new_shared(HashSet::new()),
            telemetry_pids: new_shared(HashMap::new()),
        };
        let sink = Arc::new(state.sink());
        state
            .sessions
            .set_lifecycle_listener(move |session, event| sink.handle_lifecycle(session, event));
        let hot_reload = Arc::clone(&state.hot_reload);
        state
            .sessions
            .set_launch_preparer(move |request, session_id| {
                prepare_hot_reload_launch(&hot_reload, request, session_id)
            });
        state
    }

    fn sink(&self) -> DebugEventSink {
        DebugEventSink {
            workspace_path: self.workspace_path.clone(),
            change_tracker: Arc::clone(&self.change_tracker),
            virtual_variables: Arc::clone(&self.virtual_variables),
            console_store: Arc::clone(&self.console_store),
            perftip_tracker: Arc::clone(&self.perftip_tracker),
            history_store: Arc::clone(&self.history_store),
            timeline_store: Arc::clone(&self.timeline_store),
            telemetry: Arc::clone(&self.telemetry),
            profiler: Arc::clone(&self.profiler),
            hot_reload: Arc::clone(&self.hot_reload),
            exception_settings: Arc::clone(&self.exception_settings),
            snapshot_ids: Arc::clone(&self.snapshot_ids),
            finished_sessions: Arc::clone(&self.finished_sessions),
            telemetry_pids: Arc::clone(&self.telemetry_pids),
        }
    }

    // -----------------------------------------------------------------------
    // Lifecycle-aware operations used by WorkspaceTools
    // -----------------------------------------------------------------------

    pub(crate) fn launch(&self, request: DebugLaunchRequest) -> DebugStartResult {
        let result = self.sessions.launch_session(request);
        if result.started
            && let Some(session_id) = result.session_id
            && let Some(session) = self.sessions.get_session(session_id)
        {
            self.sink().ensure_session_diagnostics(&session);
        }
        result
    }

    pub(crate) fn attach(&self, request: DebugAttachRequest) -> DebugStartResult {
        let pid = request.pid;
        let diagnostic_tools_enabled = request.diagnostic_tools_enabled;
        let result = self.sessions.attach_session(request);
        if result.started
            && let Some(session_id) = result.session_id
            && diagnostic_tools_enabled
            && let Some(session) = self.sessions.get_session(session_id)
        {
            self.sink()
                .start_telemetry_if_needed(session_id, pid, session.origin_ms());
        }
        result
    }

    pub(crate) fn restart(&self, session_id: u64) -> DebugStartResult {
        let previous = self.sessions.get_session(session_id);
        match self.sessions.restart_session(session_id) {
            Ok(result) => {
                if let Some(session) = previous {
                    self.sink().finish_session(&session, "restarted");
                }
                if result.started
                    && let Some(new_id) = result.session_id
                    && let Some(session) = self.sessions.get_session(new_id)
                {
                    self.sink().ensure_session_diagnostics(&session);
                }
                result
            }
            Err(message) => DebugStartResult {
                started: false,
                session_id: Some(session_id),
                error_state: Some("failed".to_string()),
                message,
            },
        }
    }

    pub(crate) fn stop(&self, session_id: u64) {
        let _ = self.sessions.stop_session(session_id);
        if let Some(session) = self.sessions.get_session(session_id) {
            self.sink().finish_session(&session, "stopped");
        }
    }

    pub(crate) fn detach(&self, session_id: u64) {
        let _ = self.sessions.detach_session(session_id);
        if let Some(session) = self.sessions.get_session(session_id) {
            self.sink().finish_session(&session, "detached");
        }
    }

    pub(crate) fn apply_hot_reload(
        &self,
        session_id: u64,
        updated_files: Vec<DebugEnvVar>,
    ) -> HotReloadApplyResult {
        let updated_sources: Vec<HotReloadSourceFile> = updated_files
            .into_iter()
            .map(|file| HotReloadSourceFile::new(canonicalize_updated_path(&file.key), file.value))
            .collect();
        let result = self
            .hot_reload
            .apply_code_changes(session_id, updated_sources, None);
        crate::events::dispatch(result.clone());
        let sink = self.sink();
        let origin_ms = self
            .sessions
            .get_session(session_id)
            .map(|session| session.origin_ms())
            .unwrap_or_else(now_ms);
        let title = if result.applied {
            "Hot Reload applied"
        } else if result.requires_rebuild_and_restart {
            "Hot Reload requires rebuild"
        } else {
            "Hot Reload update"
        };
        sink.record_timeline(
            session_id,
            origin_ms,
            DiagnosticEventCategory::HotReload,
            title,
            result.summary.clone(),
            None,
            None,
            None,
            None,
        );
        result
    }

    pub(crate) fn take_memory_snapshot(&self, session_id: u64) -> MemorySnapshotSummary {
        let Some(session) = self.sessions.get_session(session_id) else {
            return blocked_memory_summary(
                session_id,
                "Debug session was not found. Start or attach a debug session before taking a memory snapshot.",
            );
        };
        let snapshot = session.snapshot();
        let Some(pid) = snapshot.pid else {
            return blocked_memory_summary(
                session_id,
                "The debuggee process is not available. Wait for the process to start, then take a memory snapshot.",
            );
        };
        let origin_ms = session.origin_ms();
        let relative_ms = now_ms().saturating_sub(origin_ms);
        let summary = lock(&self.memory_snapshots).take_snapshot(session_id, pid, relative_ms);
        let sink = self.sink();
        let detail = match (&summary.error_message, summary.status.as_str()) {
            (Some(error), _) => error.clone(),
            (None, status) => format!(
                "Captured {} objects ({} bytes, status: {status}).",
                summary.total_objects, summary.total_heap_bytes
            ),
        };
        let snapshot_id = summary.snapshot_id;
        sink.record_timeline(
            session_id,
            origin_ms,
            DiagnosticEventCategory::MemorySnapshot,
            format!("Memory snapshot #{snapshot_id}"),
            detail,
            None,
            None,
            None,
            None,
        );
        summary
    }

    pub(crate) fn set_cpu_profiling(&self, session_id: u64, enabled: bool) -> bool {
        if !enabled {
            self.profiler.stop_recording(session_id);
            return !self.profiler.is_recording(session_id);
        }
        let Some(session) = self.sessions.get_session(session_id) else {
            return false;
        };
        let Some(pid) = session.pid() else {
            return false;
        };
        if self
            .profiler
            .start_recording_with_origin(session_id, pid, session.origin_ms())
            .is_err()
        {
            return false;
        }
        self.profiler.is_recording(session_id)
    }

    pub(crate) fn resolve_cpu_frame_source(
        &self,
        session_id: u64,
        identity: Option<CpuFrameSourceIdentity>,
        is_external_code: bool,
        is_unresolved: bool,
    ) -> CpuFrameSourceResolution {
        let session_current = || {
            if lock(&self.finished_sessions).contains(&session_id) {
                return false;
            }
            self.sessions.get_session(session_id).is_some_and(|session| {
                !matches!(
                    session.stage(),
                    DebugSessionStage::Exited | DebugSessionStage::Failed
                )
            })
        };
        let unavailable = || CpuFrameSourceResolution {
            session_id,
            resolved: false,
            location: None,
            unavailable_reason: Some(CpuFrameSourceUnavailableReason::SessionUnavailable),
            message: "The debug session changed before the CPU frame source resolved. Select the frame again from the current session.".to_string(),
        };
        if !session_current() {
            return unavailable();
        }
        let result = self.profiler.resolve_cpu_frame_source(
            session_id,
            identity,
            is_external_code,
            is_unresolved,
        );
        if !session_current() {
            return unavailable();
        }
        result
    }

}

fn blocked_memory_summary(session_id: u64, message: &str) -> MemorySnapshotSummary {
    MemorySnapshotSummary {
        snapshot_id: 0,
        session_id,
        timestamp_ms: now_ms(),
        relative_ms: 0,
        total_objects: 0,
        total_heap_bytes: 0,
        objects_diff: 0,
        heap_bytes_diff: 0,
        status: "blocked".to_string(),
        error_message: Some(message.to_string()),
    }
}

fn canonicalize_updated_path(path: &str) -> String {
    let trimmed = path.trim();
    if trimmed.is_empty() {
        return String::new();
    }
    std::fs::canonicalize(trimmed)
        .map(|resolved| resolved.to_string_lossy().into_owned())
        .unwrap_or_else(|_| canonicalize_or_normalize(trimmed))
}

// ---------------------------------------------------------------------------
// Hot Reload launch preparation
// ---------------------------------------------------------------------------

const MAX_BASELINE_SOURCE_FILES: usize = 512;
const MAX_BASELINE_SOURCE_BYTES: u64 = 2 * 1024 * 1024;

fn prepare_hot_reload_launch(
    hot_reload: &HotReloadSession,
    request: &DebugLaunchRequest,
    session_id: u64,
) -> Option<Vec<DebugEnvVar>> {
    if !request.hot_reload_enabled {
        return None;
    }
    let dir = resolver::resolve_hot_reload_dir(
        request.bundled_hot_reload_dir.as_deref().map(Path::new),
    )?;
    let assembly = Path::new(&request.program_path);
    if !assembly.is_file() {
        return None;
    }
    let baseline_sources = collect_baseline_sources(request);
    if baseline_sources.is_empty() {
        return None;
    }
    match hot_reload.prepare_launch_environment(session_id, &dir, assembly, baseline_sources) {
        Ok(env) => Some(env),
        Err(_) => {
            hot_reload.cleanup_session(session_id);
            None
        }
    }
}

fn collect_baseline_sources(request: &DebugLaunchRequest) -> Vec<HotReloadSourceFile> {
    let project = Path::new(&request.project_path);
    let working = Path::new(&request.working_dir);
    let root = project
        .parent()
        .filter(|dir| dir.is_dir())
        .or_else(|| working.is_dir().then_some(working));
    let Some(root) = root else {
        return Vec::new();
    };
    let mut paths = Vec::new();
    collect_csharp_files(root, 0, &mut paths);
    paths.sort();
    paths.truncate(MAX_BASELINE_SOURCE_FILES);
    let mut sources = Vec::with_capacity(paths.len());
    for path in paths {
        let Ok(metadata) = std::fs::metadata(&path) else {
            continue;
        };
        if metadata.len() > MAX_BASELINE_SOURCE_BYTES {
            continue;
        }
        let Ok(text) = std::fs::read_to_string(&path) else {
            continue;
        };
        let canonical = std::fs::canonicalize(&path).unwrap_or(path);
        sources.push(HotReloadSourceFile::new(
            canonical.to_string_lossy().into_owned(),
            text,
        ));
    }
    sources
}

fn collect_csharp_files(dir: &Path, depth: usize, out: &mut Vec<PathBuf>) {
    if depth > 8 || out.len() >= MAX_BASELINE_SOURCE_FILES {
        return;
    }
    let Ok(entries) = std::fs::read_dir(dir) else {
        return;
    };
    for entry in entries.flatten() {
        if out.len() >= MAX_BASELINE_SOURCE_FILES {
            return;
        }
        let path = entry.path();
        let name = entry.file_name().to_string_lossy().into_owned();
        let Ok(file_type) = entry.file_type() else {
            continue;
        };
        if file_type.is_dir() {
            if name.starts_with('.')
                || matches!(
                    name.as_str(),
                    "bin" | "obj" | "node_modules" | "target" | "TestResults"
                )
            {
                continue;
            }
            collect_csharp_files(&path, depth + 1, out);
        } else if file_type.is_file() && path.extension().is_some_and(|ext| ext == "cs") {
            out.push(path);
        }
    }
}

// ---------------------------------------------------------------------------
// Runtime event sink (session lifecycle side effects)
// ---------------------------------------------------------------------------

#[derive(Clone)]
struct DebugEventSink {
    workspace_path: String,
    change_tracker: Arc<VariableChangeTracker>,
    virtual_variables: Arc<VirtualVariableStore>,
    console_store: Arc<Mutex<DebugConsoleStore>>,
    perftip_tracker: Arc<Mutex<PerfTipTracker>>,
    history_store: Arc<Mutex<HistoricalSnapshotStore>>,
    timeline_store: Arc<Mutex<EventsTimelineStore>>,
    telemetry: Arc<TelemetryCollector>,
    profiler: Arc<CpuProfiler>,
    hot_reload: Arc<HotReloadSession>,
    exception_settings: Arc<Mutex<ExceptionSettingsStore>>,
    snapshot_ids: Arc<Mutex<HashMap<u64, u64>>>,
    finished_sessions: Arc<Mutex<HashSet<u64>>>,
    telemetry_pids: Arc<Mutex<HashMap<u64, u32>>>,
}

impl DebugEventSink {
    fn handle_lifecycle(self: &Arc<Self>, session: &Arc<DebugSession>, event: SessionLifecycleEvent) {
        let session_id = session.session_id();
        let origin_ms = session.origin_ms();
        lock(&self.timeline_store).start_session(session_id, origin_ms);
        self.telemetry.set_session_origin(session_id, origin_ms);
        match event {
            SessionLifecycleEvent::Running | SessionLifecycleEvent::Continued => {
                self.on_running(session);
            }
            SessionLifecycleEvent::Stopped => self.on_stopped(session),
            SessionLifecycleEvent::Output(output) => self.on_output(session, output),
            SessionLifecycleEvent::Module(module) => self.on_module(session, module),
            SessionLifecycleEvent::Process(_) => self.ensure_session_diagnostics(session),
            SessionLifecycleEvent::Exited => self.finish_session(session, "exited"),
            SessionLifecycleEvent::Terminated => self.finish_session(session, "terminated"),
            SessionLifecycleEvent::Closed => self.finish_session(session, "closed"),
        }
    }

    fn on_running(&self, session: &DebugSession) {
        let session_id = session.session_id();
        let now = now_ms();
        {
            let mut tracker = lock(&self.perftip_tracker);
            if !tracker.is_running(session_id) {
                tracker.on_resumed(session_id, now);
            }
        }
        self.telemetry.set_paused(session_id, false);
        self.virtual_variables.clear_session(session_id);
        lock(&self.history_store).return_to_live(session_id);
    }

    fn on_stopped(self: &Arc<Self>, session: &Arc<DebugSession>) {
        let snapshot = session.snapshot();
        if snapshot.stage != DebugSessionStage::Paused {
            return;
        }
        let session_id = snapshot.session_id;
        let stop_generation = snapshot.stop_generation;
        let now = now_ms();
        let perf_elapsed = lock(&self.perftip_tracker).on_stopped(session_id, now);
        let elapsed_ms = perf_elapsed.or(snapshot.elapsed_since_resume_ms);
        self.telemetry.set_paused(session_id, true);

        let reason = snapshot.stop_reason.unwrap_or(DebugStopReason::Other);
        let console_category = if reason == DebugStopReason::Exception {
            DebugConsoleCategory::Exception
        } else {
            DebugConsoleCategory::Pause
        };
        self.append_console(
            session_id,
            console_category,
            snapshot.summary_message.clone(),
            0,
            false,
            None,
        );

        let snapshot_id = self.allocate_snapshot_id(session_id);
        let (category, title) = match reason {
            DebugStopReason::Breakpoint | DebugStopReason::FunctionBreakpoint => {
                (DiagnosticEventCategory::Breakpoint, "Breakpoint hit")
            }
            DebugStopReason::RunToCursor => {
                (DiagnosticEventCategory::Breakpoint, "Run to cursor")
            }
            DebugStopReason::Step => (DiagnosticEventCategory::Step, "Step completed"),
            DebugStopReason::Exception => (DiagnosticEventCategory::Exception, "Exception thrown"),
            DebugStopReason::Entry => (DiagnosticEventCategory::Lifecycle, "Paused at entry"),
            DebugStopReason::Pause | DebugStopReason::Other => {
                (DiagnosticEventCategory::Lifecycle, "Debugger paused")
            }
        };
        self.record_timeline(
            session_id,
            session.origin_ms(),
            category,
            title,
            snapshot.summary_message.clone(),
            snapshot.current_file.clone(),
            snapshot.current_line,
            Some(snapshot_id),
            elapsed_ms,
        );

        self.spawn_snapshot_capture(
            Arc::clone(session),
            snapshot_id,
            stop_generation,
            reason,
            elapsed_ms,
        );
        if reason == DebugStopReason::Exception {
            self.spawn_exception_helper(Arc::clone(session), stop_generation);
        }
    }

    fn allocate_snapshot_id(&self, session_id: u64) -> u64 {
        let mut next = lock(&self.snapshot_ids);
        let value = next.entry(session_id).or_insert(1);
        let id = *value;
        *value += 1;
        id
    }

    #[allow(clippy::too_many_arguments)]
    fn spawn_snapshot_capture(
        self: &Arc<Self>,
        session: Arc<DebugSession>,
        snapshot_id: u64,
        stop_generation: u64,
        reason: DebugStopReason,
        elapsed_ms: Option<u64>,
    ) {
        let sink = Arc::clone(self);
        let session_id = session.session_id();
        let _ = thread::Builder::new()
            .name(format!("mink-debug-snapshot-{session_id}"))
            .spawn(move || {
                let _ = catch_unwind(AssertUnwindSafe(|| {
                    sink.capture_snapshot(
                        session,
                        snapshot_id,
                        stop_generation,
                        reason,
                        elapsed_ms,
                    );
                }));
            });
    }

    fn capture_snapshot(
        &self,
        session: Arc<DebugSession>,
        snapshot_id: u64,
        stop_generation: u64,
        reason: DebugStopReason,
        elapsed_ms: Option<u64>,
    ) {
        let snapshot = session.snapshot();
        if snapshot.stage != DebugSessionStage::Paused
            || snapshot.stop_generation != stop_generation
        {
            return;
        }
        let session_id = snapshot.session_id;
        let inspector = SessionDapInspector::new(Arc::clone(&session));
        let mut frames = if let Some(thread_id) = snapshot.active_thread_id {
            inspection::fetch_call_stack(
                session_id,
                stop_generation,
                thread_id,
                Path::new(&self.workspace_path),
                false,
                false,
                &inspector,
            )
            .unwrap_or_default()
        } else {
            Vec::new()
        };
        frames.truncate(32);
        let frame_id = snapshot
            .active_frame_id
            .or_else(|| frames.first().map(|frame| frame.frame_id))
            .unwrap_or(0);
        let variables = inspection::fetch_variables(
            session_id,
            stop_generation,
            frame_id,
            snapshot.current_file.as_deref(),
            snapshot.current_line.unwrap_or(0),
            None,
            &self.change_tracker,
            &inspector,
        )
        .ok();
        let current = session.snapshot();
        if current.stop_generation != stop_generation
            || current.stage != DebugSessionStage::Paused
        {
            return;
        }
        let history_snapshot = DebugHistoricalSnapshot {
            snapshot_id,
            session_id,
            stop_generation,
            timestamp_ms: now_ms(),
            reason,
            source_file: snapshot.current_file,
            source_line: snapshot.current_line,
            elapsed_ms,
            active_thread_id: snapshot.active_thread_id,
            frames,
            locals: variables
                .as_ref()
                .map(|vars| vars.locals.clone())
                .unwrap_or_default(),
            autos: variables
                .as_ref()
                .map(|vars| vars.autos.clone())
                .unwrap_or_default(),
        };
        lock(&self.history_store).record_stop_snapshot(history_snapshot);
    }

    fn spawn_exception_helper(self: &Arc<Self>, session: Arc<DebugSession>, stop_generation: u64) {
        let sink = Arc::clone(self);
        let session_id = session.session_id();
        let _ = thread::Builder::new()
            .name(format!("mink-debug-exception-{session_id}"))
            .spawn(move || {
                let _ = catch_unwind(AssertUnwindSafe(|| {
                    sink.capture_exception_helper(session, stop_generation);
                }));
            });
    }

    fn capture_exception_helper(&self, session: Arc<DebugSession>, stop_generation: u64) {
        let snapshot = session.snapshot();
        if snapshot.stage != DebugSessionStage::Paused
            || snapshot.stop_generation != stop_generation
            || snapshot.stop_reason != Some(DebugStopReason::Exception)
        {
            return;
        }
        let session_id = snapshot.session_id;
        let thread_id = snapshot.active_thread_id.unwrap_or(0);
        let frame_id = snapshot.active_frame_id.unwrap_or(0);
        let inspector = SessionDapInspector::new(Arc::clone(&session));
        if let Ok(mut info) = inspection::build_exception_helper(
            session_id,
            stop_generation,
            thread_id,
            frame_id,
            snapshot.current_file.as_deref(),
            snapshot.current_line,
            false,
            &inspector,
        ) && session.stop_generation() == stop_generation
        {
            info.break_when_thrown_enabled = lock(&self.exception_settings)
                .is_break_when_thrown_enabled(&info.exception_type);
            crate::events::dispatch(info);
        }
    }

    fn on_output(&self, session: &DebugSession, output: DapOutputEvent) {
        let session_id = session.session_id();
        let message = output
            .output
            .trim_end_matches(['\r', '\n'])
            .to_string();
        if message.is_empty() {
            return;
        }
        let category = match output
            .category
            .as_deref()
            .map(str::trim)
            .map(str::to_ascii_lowercase)
            .as_deref()
        {
            Some("stderr") => DebugConsoleCategory::Stderr,
            Some("console") | Some("debug") => DebugConsoleCategory::DebugWrite,
            Some("module") => DebugConsoleCategory::Module,
            _ => DebugConsoleCategory::Stdout,
        };
        self.append_console(session_id, category, message.clone(), 0, false, None);
        let is_debug_write = category == DebugConsoleCategory::DebugWrite
            || message.to_ascii_lowercase().contains("debug.writeline");
        self.record_timeline(
            session_id,
            session.origin_ms(),
            DiagnosticEventCategory::Output,
            if is_debug_write {
                "Debug.WriteLine"
            } else {
                "Output"
            },
            message,
            None,
            None,
            None,
            None,
        );
    }

    fn on_module(&self, session: &DebugSession, event: DapModuleEvent) {
        let session_id = session.session_id();
        let message = match &event.module {
            Some(module) => {
                let path = module
                    .path
                    .as_deref()
                    .map(str::trim)
                    .filter(|path| !path.is_empty());
                match path {
                    Some(path) => format!(
                        "Module {} ({}) {}",
                        module.name.trim(),
                        path,
                        event.reason.trim()
                    ),
                    None => format!("Module {} {}", module.name.trim(), event.reason.trim()),
                }
            }
            None => format!("Module event {}", event.reason.trim()),
        };
        self.append_console(
            session_id,
            DebugConsoleCategory::Module,
            message,
            0,
            false,
            None,
        );
    }

    fn ensure_session_diagnostics(&self, session: &DebugSession) {
        let session_id = session.session_id();
        let origin_ms = session.origin_ms();
        lock(&self.timeline_store).start_session(session_id, origin_ms);
        self.telemetry.set_session_origin(session_id, origin_ms);
        let enabled = session
            .launch_request()
            .map(|request| request.diagnostic_tools_enabled)
            .or_else(|| {
                session
                    .attach_request()
                    .map(|request| request.diagnostic_tools_enabled)
            })
            .unwrap_or(false);
        if !enabled {
            return;
        }
        if let Some(pid) = session.pid() {
            self.start_telemetry_if_needed(session_id, pid, origin_ms);
        }
    }

    fn start_telemetry_if_needed(&self, session_id: u64, pid: u32, session_origin_ms: u64) {
        {
            let pids = lock(&self.telemetry_pids);
            if pids.get(&session_id) == Some(&pid) && self.telemetry.is_collecting(session_id) {
                return;
            }
        }
        if self
            .telemetry
            .start_collector_with_origin(session_id, pid, session_origin_ms)
            .is_ok()
        {
            lock(&self.telemetry_pids).insert(session_id, pid);
        }
    }

    fn finish_session(&self, session: &DebugSession, kind: &str) {
        let session_id = session.session_id();
        if !lock(&self.finished_sessions).insert(session_id) {
            return;
        }
        self.stop_session_services(session_id);
        let snapshot = session.snapshot();
        let detail = snapshot
            .error_message
            .clone()
            .filter(|message| !message.trim().is_empty())
            .unwrap_or_else(|| snapshot.summary_message.clone());
        self.record_timeline(
            session_id,
            session.origin_ms(),
            DiagnosticEventCategory::Lifecycle,
            format!("Debug session {kind}"),
            detail,
            None,
            None,
            None,
            snapshot.elapsed_since_resume_ms,
        );
    }

    fn stop_session_services(&self, session_id: u64) {
        self.telemetry.stop_collector(session_id);
        self.profiler.stop_recording(session_id);
        self.profiler.clear_source_state(session_id);
        self.hot_reload.cleanup_session(session_id);
        lock(&self.perftip_tracker).remove_session(session_id);
        self.virtual_variables.clear_session(session_id);
        self.change_tracker.clear_session(session_id);
        lock(&self.telemetry_pids).remove(&session_id);
    }

    fn append_console(
        &self,
        session_id: u64,
        category: DebugConsoleCategory,
        message: String,
        variables_reference: u64,
        has_children: bool,
        type_name: Option<String>,
    ) {
        let entry = lock(&self.console_store).append(DebugConsoleEntry {
            session_id,
            seq: 0,
            timestamp_ms: now_ms(),
            category,
            message,
            variables_reference,
            has_children,
            type_name,
        });
        crate::events::dispatch(entry);
    }

    #[allow(clippy::too_many_arguments)]
    fn record_timeline(
        &self,
        session_id: u64,
        session_origin_ms: u64,
        category: DiagnosticEventCategory,
        title: impl Into<String>,
        detail: impl Into<String>,
        source_file: Option<String>,
        source_line: Option<u32>,
        snapshot_id: Option<u64>,
        elapsed_ms: Option<u64>,
    ) {
        let mut timeline = lock(&self.timeline_store);
        timeline.start_session(session_id, session_origin_ms);
        let event = timeline.record_event_with_context(
            session_id,
            now_ms(),
            category,
            title,
            detail,
            source_file,
            source_line,
            snapshot_id,
            elapsed_ms,
        );
        drop(timeline);
        crate::events::dispatch(event);
    }
}

// ---------------------------------------------------------------------------
// Shutdown
// ---------------------------------------------------------------------------

struct DebugShutdownPlan {
    sessions: Arc<DebugSessionManager>,
    sink: DebugEventSink,
    reason_suffix: String,
}

/// Interrupted debug work collected under the workspace lock during shutdown.
pub(crate) struct DebugShutdown {
    pub(crate) interrupted: Vec<String>,
    pub(crate) events: Vec<crate::events::Event>,
    plan: Option<DebugShutdownPlan>,
}

/// Stops workspace-owned debug sessions while holding the workspace lock.
pub(crate) fn shutdown_locked(inner: &mut Inner, reason_suffix: &str) -> DebugShutdown {
    let state = inner.debug.clone();
    let snapshots = state.sessions.list_sessions();
    let mut interrupted = Vec::new();
    for snapshot in &snapshots {
        if matches!(
            snapshot.stage,
            DebugSessionStage::Exited | DebugSessionStage::Failed
        ) {
            continue;
        }
        let name = if !snapshot.project_name.trim().is_empty() {
            snapshot.project_name.clone()
        } else if !snapshot.process_name.trim().is_empty() {
            snapshot.process_name.clone()
        } else {
            format!("debug session {}", snapshot.session_id)
        };
        interrupted.push(name);
    }
    let plan = DebugShutdownPlan {
        sessions: Arc::clone(&state.sessions),
        sink: state.sink(),
        reason_suffix: reason_suffix.trim().to_string(),
    };
    DebugShutdown {
        interrupted,
        events: Vec::new(),
        plan: Some(plan),
    }
}

/// Finalizes shutdown work after the workspace lock is released.
pub(crate) fn finish_shutdown(shutdown: DebugShutdown) {
    if let Some(plan) = shutdown.plan {
        let session_ids: Vec<u64> = plan
            .sessions
            .list_sessions()
            .into_iter()
            .map(|snapshot| snapshot.session_id)
            .collect();
        let _ = plan.sessions.shutdown_all(&plan.reason_suffix);
        for session_id in session_ids {
            if let Some(session) = plan.sessions.get_session(session_id) {
                plan.sink.finish_session(&session, "stopped");
            }
            plan.sink.stop_session_services(session_id);
        }
    }
    for event in shutdown.events {
        crate::events::dispatch(event);
    }
}
