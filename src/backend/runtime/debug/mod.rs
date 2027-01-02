//! .NET debugger backend (#115–#126, #242, #248, #250–#252, #259, #490,
//! #819, #821–#824).
//!
//! Wave 0 provides the public UniFFI contracts, the bundled-first debugger and
//! Hot Reload resolver, and module skeletons for the debugger subsystems.
//! Wave 1.5 wires live DAP sessions to inspection, diagnostics, history,
//! console, timeline, and Hot Reload state.

use std::collections::{HashMap, VecDeque};
use std::panic::{AssertUnwindSafe, catch_unwind};
use std::path::{Path, PathBuf};
use std::sync::{Arc, Mutex, MutexGuard, Weak};
use std::thread;
use std::time::Duration;

use crate::tools::Inner;

pub mod app_input;
pub mod breakpoints;
mod cpu_source;
pub mod dap;
pub mod diagnostics_ipc;
pub mod events_timeline;
pub mod format;
pub mod history;
pub mod hot_reload;
pub mod hot_reload_project;
mod line_diff;
pub mod inspection;
pub mod memory_snapshot;
pub mod model;
pub mod output;
pub mod processes;
pub mod profiler;
pub mod resolver;
pub mod session;
mod thread_cpu;
mod web_launch;

pub use app_input::{ApplicationInputResult, ApplicationInputState, ApplicationInputStatus};
pub use model::*;

use breakpoints::{ExceptionSettingsStore, canonicalize_or_normalize};
use dap::{DapError, DapExceptionInfo, DapModuleEvent, DapOutputEvent, DapStackFrame};
use diagnostics_ipc::TelemetryCollector;
use events_timeline::EventsTimelineStore;
use history::{HistoricalSnapshotStore, PerfTipTracker, now_ms};
use hot_reload::{
    HotReloadApplyFiles, HotReloadApplyResponse, HotReloadSession, HotReloadSourceFile,
    HotReloadTransportError, LineUpdateSource, not_prepared_result, running_required_result,
    unsupported_result,
};
use inspection::{
    DebugConsoleStore, DapInspector, PinnedDataTipStore, RawDapEvaluateResult, RawDapExceptionInfo,
    RawDapScope, RawDapSetVariableResult, RawDapStackFrame, RawDapThread, RawDapVariable,
    StopInspectionCache, VariableChangeTracker, VirtualVariableStore, WatchStore,
};
use memory_snapshot::MemorySnapshotManager;
use output::DebugOutputBatcher;
use profiler::CpuProfiler;
use session::{DebugSession, DebugSessionManager, SessionLifecycleEvent};
use web_launch::WebLaunchManager;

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
    let type_name = field("fullTypeName")
        .or_else(|| field("typeName"))
        .or_else(|| field("exceptionType"))
        .or_else(|| Some(info.exception_id.clone()).filter(|id| id.contains('.')));
    let mut raw = RawDapExceptionInfo {
        break_mode: info.break_mode.clone().unwrap_or_default(),
        exception_id: info.exception_id.clone(),
        description: info.description.clone(),
        type_name,
        message: field("message").or(info.description),
        stack_trace: field("stackTrace"),
        inner_exceptions: parse_inner_exceptions(details.get("innerException")),
    };
    if raw.message.is_none() {
        raw.message = raw.description.clone();
    }
    raw
}

fn parse_inner_exceptions(value: Option<&serde_json::Value>) -> Vec<RawDapExceptionInfo> {
    match value {
        Some(serde_json::Value::Array(items)) => {
            items.iter().filter_map(parse_exception_detail).collect()
        }
        Some(object @ serde_json::Value::Object(_)) => {
            parse_exception_detail(object).into_iter().collect()
        }
        _ => Vec::new(),
    }
}

fn parse_exception_detail(value: &serde_json::Value) -> Option<RawDapExceptionInfo> {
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
    let type_name = field("fullTypeName")
        .or_else(|| field("typeName"))
        .or_else(|| field("exceptionType"));
    let exception_id = field("exceptionId")
        .or_else(|| type_name.clone())
        .unwrap_or_default();
    let description = field("description");
    Some(RawDapExceptionInfo {
        break_mode: field("breakMode").unwrap_or_default(),
        exception_id,
        description: description.clone(),
        type_name,
        message: field("message").or(description),
        stack_trace: field("stackTrace"),
        inner_exceptions: parse_inner_exceptions(value.get("innerException")),
    })
}

// ---------------------------------------------------------------------------
// Workspace-scoped debug state
// ---------------------------------------------------------------------------

fn new_shared<T>(value: T) -> Arc<Mutex<T>> {
    Arc::new(Mutex::new(value))
}

/// Ended sessions whose console, timeline, snapshots and profile stay readable.
const RETAINED_ENDED_SESSIONS: usize = 1;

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
    pub(crate) memory_snapshots: Arc<MemorySnapshotManager>,
    pub(crate) hot_reload: Arc<HotReloadSession>,
    pub(crate) exception_settings: Arc<Mutex<ExceptionSettingsStore>>,
    pub(crate) stop_cache: Arc<StopInspectionCache>,
    pub(crate) output_batcher: DebugOutputBatcher,
    web_launch: Arc<WebLaunchManager>,
    /// Ended sessions still kept for review, oldest first.
    ended_sessions: Arc<Mutex<VecDeque<u64>>>,
    finish_lock: Arc<Mutex<()>>,
    telemetry_pids: Arc<Mutex<HashMap<u64, u32>>>,
}

impl DebugState {
    /// Tells the user why a step did nothing: the adapter refuses one when the
    /// thread has no line of their code to step from (#1110).
    pub(crate) fn report_step_refused(&self, session_id: u64, command: &str, error: &str) {
        self.sink().append_console(
            session_id,
            DebugConsoleCategory::ReplError,
            format!(
                "{command} did not run. If this thread is not running any of your code, choose Continue, or use Run to Cursor on the line you want to reach. ({error})"
            ),
            0,
            false,
            None,
        );
    }

    pub(crate) fn new(workspace_path: String, storage_dir: PathBuf) -> Self {
        let web_launch = Arc::new(WebLaunchManager::new_native(PathBuf::from(
            &workspace_path,
        )));
        Self::new_with_web_launch(workspace_path, storage_dir, web_launch)
    }

    #[cfg(test)]
    pub(crate) fn new_with_web_host(
        workspace_path: String,
        storage_dir: PathBuf,
        host: Arc<dyn web_launch::WebLaunchHost>,
    ) -> Self {
        let web_launch = Arc::new(WebLaunchManager::new(
            PathBuf::from(&workspace_path),
            host,
        ));
        Self::new_with_web_launch(workspace_path, storage_dir, web_launch)
    }

    fn new_with_web_launch(
        workspace_path: String,
        storage_dir: PathBuf,
        web_launch: Arc<WebLaunchManager>,
    ) -> Self {
        let sessions = Arc::new(DebugSessionManager::new(&workspace_path, &storage_dir));
        let exception_settings = sessions.exception_settings();
        let console_store = new_shared(DebugConsoleStore::new());
        let timeline_store = new_shared(EventsTimelineStore::default());
        let output_batcher =
            DebugOutputBatcher::new(Arc::clone(&console_store), Arc::clone(&timeline_store));
        let state = Self {
            workspace_path,
            storage_dir: storage_dir.clone(),
            sessions,
            change_tracker: Arc::new(VariableChangeTracker::new()),
            virtual_variables: Arc::new(VirtualVariableStore::new()),
            watch_store: WatchStore::new(&storage_dir),
            pinned_datatips: PinnedDataTipStore::new(&storage_dir),
            console_store,
            perftip_tracker: new_shared(PerfTipTracker::new()),
            history_store: new_shared(HistoricalSnapshotStore::new()),
            timeline_store,
            telemetry: Arc::new(TelemetryCollector::new()),
            profiler: Arc::new(CpuProfiler::new()),
            memory_snapshots: Arc::new(MemorySnapshotManager::new()),
            hot_reload: Arc::new(HotReloadSession::new()),
            exception_settings,
            stop_cache: Arc::new(StopInspectionCache::new()),
            output_batcher,
            web_launch,
            ended_sessions: new_shared(VecDeque::new()),
            finish_lock: new_shared(()),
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
        let web_launch_observer = Arc::clone(&state.web_launch);
        state
            .sessions
            .set_launch_observer(move |request, session_id| {
                web_launch_observer.begin(session_id, request);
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
            stop_cache: Arc::clone(&self.stop_cache),
            output_batcher: self.output_batcher.clone(),
            web_launch: Arc::clone(&self.web_launch),
            sessions: Arc::downgrade(&self.sessions),
            memory_snapshots: Arc::clone(&self.memory_snapshots),
            ended_sessions: Arc::clone(&self.ended_sessions),
            finish_lock: Arc::clone(&self.finish_lock),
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

    pub(crate) fn application_input(&self, session_id: u64) -> ApplicationInputStatus {
        match self.sessions.get_session(session_id) {
            Some(session) => session.application_input(),
            None => ApplicationInputStatus {
                session_id,
                state: ApplicationInputState::Exited,
                process_generation: 0,
                process_id: None,
                message: "That debug session has ended.".to_string(),
            },
        }
    }

    pub(crate) fn send_input(
        &self,
        session_id: u64,
        process_generation: u64,
        line: &str,
    ) -> ApplicationInputResult {
        match self.sessions.get_session(session_id) {
            Some(session) => session.send_input(process_generation, line),
            None => ApplicationInputResult {
                accepted: false,
                state: ApplicationInputState::Exited,
                message: "That debug session has ended.".to_string(),
            },
        }
    }

    pub(crate) fn detach(&self, session_id: u64) {
        let _ = self.sessions.detach_session(session_id);
        if let Some(session) = self.sessions.get_session(session_id) {
            self.sink().finish_session(&session, "detached");
        }
    }

    fn hot_reload_transport_error(error: DapError) -> HotReloadTransportError {
        const ADAPTER_TIMEOUT: &str = "Command execution timed out.";
        match error {
            DapError::RequestFailed { message, .. } if message.contains(ADAPTER_TIMEOUT) => {
                // netcoredbg replies after 15 s while the command keeps running and
                // may still change the code, so this is not a rejection.
                HotReloadTransportError::Unknown(format!(
                    "the debug adapter timed out while applying the Hot Reload delta; the update may still complete ({message})"
                ))
            }
            DapError::RequestFailed { message, .. } => HotReloadTransportError::Rejected(message),
            error => HotReloadTransportError::Unknown(error.to_string()),
        }
    }

    fn parse_hot_reload_apply_response(
        body: &serde_json::Value,
    ) -> Result<HotReloadApplyResponse, HotReloadTransportError> {
        let bool_field = |name: &str| {
            body.get(name)
                .and_then(serde_json::Value::as_bool)
                .ok_or_else(|| {
                    HotReloadTransportError::Unknown(format!(
                        "the minkApplyDeltas response is missing {name}"
                    ))
                })
        };
        let code_applied = bool_field("codeApplied")?;
        let symbols_applied = bool_field("symbolsApplied")?;
        let handlers_run = bool_field("handlersRun")?;
        let resumed = match body.get("resumed") {
            None => true,
            Some(serde_json::Value::Bool(value)) => *value,
            Some(_) => {
                return Err(HotReloadTransportError::Unknown(
                    "the minkApplyDeltas response has invalid resumed".to_string(),
                ));
            }
        };
        let message = body
            .get("message")
            .and_then(serde_json::Value::as_str)
            .map(str::trim)
            .filter(|message| !message.is_empty())
            .map(str::to_string);
        if !code_applied {
            let message = message
                .unwrap_or_else(|| "the debug adapter did not apply the code delta".to_string());
            return Err(HotReloadTransportError::Rejected(message));
        }
        Ok(HotReloadApplyResponse {
            symbols_applied,
            handlers_run,
            resumed,
            message,
        })
    }

    fn refresh_paused_stop_after_hot_reload(
        &self,
        session_id: u64,
    ) -> Option<DebugSessionSnapshot> {
        let session = self.sessions.get_session(session_id)?;
        if session.snapshot().stage != DebugSessionStage::Paused {
            return None;
        }
        // Handlers may have resumed the process briefly and invalidated every
        // frame/variable reference; reload them under a fresh stop generation so
        // the UI refreshes its stack and variables too.
        self.stop_cache.invalidate_session(session_id);
        self.virtual_variables.clear_session(session_id);
        let snapshot = session.refresh_stop_after_hot_reload()?;
        let inspector = SessionDapInspector::new(Arc::clone(&session));
        if let Some(thread_id) = snapshot.active_thread_id {
            let _ = self.stop_cache.fetch_call_stack(
                session_id,
                snapshot.stop_generation,
                thread_id,
                Path::new(&self.workspace_path),
                false,
                false,
                &inspector,
            );
            if let Some(frame_id) = snapshot.active_frame_id {
                let _ = self.stop_cache.load_variables(
                    session_id,
                    snapshot.stop_generation,
                    thread_id,
                    frame_id,
                    snapshot.current_file.as_deref(),
                    snapshot.current_line.unwrap_or(0),
                    None,
                    &self.change_tracker,
                    &inspector,
                );
            }
        }
        crate::events::dispatch(snapshot.clone());
        Some(snapshot)
    }

    pub(crate) fn apply_hot_reload(
        &self,
        session_id: u64,
        updated_files: Vec<DebugEnvVar>,
    ) -> HotReloadApplyResult {
        let was_paused = self
            .sessions
            .get_session(session_id)
            .is_some_and(|session| session.snapshot().stage == DebugSessionStage::Paused);
        let (result, updates) = self.apply_hot_reload_checked(session_id, updated_files);
        let applied_any = result
            .modules
            .iter()
            .any(|module| module.status == HotReloadModuleStatus::Acknowledged);
        if result.applied
            || applied_any
            || matches!(
                result.outcome,
                HotReloadApplyOutcome::Uncertain | HotReloadApplyOutcome::PartiallyApplied
            )
        {
            // Hot Reload can change live values; drop cached stop reads.
            self.stop_cache.invalidate_session(session_id);
        }
        // Shift breakpoints for every module that applied with symbols, even
        // when a later module made the batch partial or uncertain.
        // An apply can also commit files without moving any line.
        self.sessions
            .shift_source_breakpoints_after_hot_reload(&updates, &self.hot_reload, session_id);
        if result.applied || applied_any {
            let _ = self.refresh_paused_stop_after_hot_reload(session_id);
        }
        crate::events::dispatch(result.clone());
        let sink = self.sink();
        let origin_ms = self
            .sessions
            .get_session(session_id)
            .map(|session| session.origin_ms())
            .unwrap_or_else(now_ms);
        for module in &result.modules {
            let (name, reason) = (&module.assembly_name, module.reason.as_deref().unwrap_or(""));
            let line = match module.status {
                HotReloadModuleStatus::Acknowledged if result.applied && module.reason.is_none() => {
                    continue;
                }
                HotReloadModuleStatus::Acknowledged if module.reason.is_some() => {
                    format!("{name}: updated ({reason})")
                }
                HotReloadModuleStatus::Acknowledged => format!("{name}: updated"),
                HotReloadModuleStatus::Failed => format!("{name}: failed. {reason}"),
                HotReloadModuleStatus::Unknown => format!("{name}: update not confirmed. {reason}"),
                HotReloadModuleStatus::Unattempted => format!("{name}: not applied"),
            };
            sink.append_console(
                session_id,
                DebugConsoleCategory::HotReload,
                format!("Hot Reload {line}"),
                0,
                false,
                None,
            );
        }
        // A clean apply and one that found nothing have no per-module line, so
        // say what happened (#1066, #1017).
        if result.applied || result.outcome == HotReloadApplyOutcome::NoChanges {
            sink.append_console(
                session_id,
                DebugConsoleCategory::HotReload,
                result.summary.clone(),
                0,
                false,
                None,
            );
        }
        if was_paused && result.applied {
            sink.append_console(
                session_id,
                DebugConsoleCategory::HotReload,
                "Code changes applied while paused. The call already running finishes the old code. The next call runs the new code.".to_string(),
                0,
                false,
                None,
            );
        }
        let title = match result.outcome {
            HotReloadApplyOutcome::Applied => "Hot Reload applied",
            HotReloadApplyOutcome::RunningRequired => "Hot Reload requires running",
            HotReloadApplyOutcome::Uncertain => "Hot Reload uncertain",
            HotReloadApplyOutcome::NoChanges => "Hot Reload update",
            HotReloadApplyOutcome::PartiallyApplied => "Hot Reload partially applied",
            HotReloadApplyOutcome::Rejected => {
                if result.requires_rebuild_and_restart {
                    "Hot Reload requires rebuild"
                } else {
                    "Hot Reload update"
                }
            }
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

    /// The source the session runs for `path`, if it can still be told.
    pub(crate) fn running_source(&self, session_id: u64, path: &str) -> Option<Arc<str>> {
        let session = self.sessions.get_session(session_id)?;
        self.hot_reload
            .running_source(session_id, path, session.origin_ms())
    }

    pub(crate) fn editor_line(&self, session_id: u64, path: &str, line: u32, buffer: &str) -> u32 {
        self.running_source(session_id, path)
            .map_or(line, |running| line_diff::map_line(&running, buffer, line))
    }

    fn apply_hot_reload_checked(
        &self,
        session_id: u64,
        updated_files: Vec<DebugEnvVar>,
    ) -> (HotReloadApplyResult, Vec<LineUpdateSource>) {
        let Some(session) = self.sessions.get_session(session_id) else {
            return (not_prepared_result(session_id), Vec::new());
        };
        let snapshot = session.snapshot();
        let process_closed = session.client().is_closed();
        let session_active = matches!(
            snapshot.stage,
            DebugSessionStage::Running | DebugSessionStage::Paused
        ) && !process_closed;
        if !session_active {
            return (
                running_required_result(session_id, Some(snapshot.stage), process_closed),
                Vec::new(),
            );
        }
        if session
            .known_capabilities()
            .is_some_and(|capabilities| !capabilities.supports_mink_hot_reload)
        {
            return (unsupported_result(session_id), Vec::new());
        }
        // Only touch updated file paths after the active-session gate.
        let updated_sources: Vec<HotReloadSourceFile> = updated_files
            .into_iter()
            .map(|file| HotReloadSourceFile::new(canonicalize_updated_path(&file.key), file.value))
            .collect();
        let sessions = Arc::clone(&self.sessions);
        let is_active = move || {
            sessions.get_session(session_id).is_some_and(|session| {
                matches!(
                    session.snapshot().stage,
                    DebugSessionStage::Running | DebugSessionStage::Paused
                ) && !session.client().is_closed()
            })
        };
        let client = session.client();
        let apply_deltas = move |files: &HotReloadApplyFiles, remaining: Duration| {
            let arguments = serde_json::json!({
                "modulePath": files.module_path.to_string_lossy(),
                "metadataPath": files.metadata_path.to_string_lossy(),
                "ilPath": files.il_path.to_string_lossy(),
                "pdbPath": files.pdb_path.to_string_lossy(),
                "lineUpdatesPath": files.line_updates_path.to_string_lossy(),
            });
            let timeout = remaining
                .min(client.request_timeout())
                .max(Duration::from_millis(1));
            let body = match client.request_with_timeout("minkApplyDeltas", Some(arguments), timeout) {
                Ok(body) => body,
                Err(error) => return Err(Self::hot_reload_transport_error(error)),
            };
            Self::parse_hot_reload_apply_response(&body)
        };
        self.hot_reload
            .apply_code_changes_checked_with_line_updates(
                session_id,
                updated_sources,
                None,
                &is_active,
                &apply_deltas,
            )
    }

    pub(crate) fn take_memory_snapshot(&self, session_id: u64) -> MemorySnapshotSummary {
        let Some(session) = self.sessions.get_session(session_id) else {
            return blocked_memory_summary(
                session_id,
                "Debug session was not found. Start or attach a debug session before taking a memory snapshot.",
            );
        };
        let snapshot = session.snapshot();
        // A heap dump induces a GC, which cannot run while the debugger holds
        // the threads suspended; asking anyway only times out (#834).
        if snapshot.stage == DebugSessionStage::Paused {
            return blocked_memory_summary(
                session_id,
                "Heap snapshots need a running app. Continue, then choose Take Snapshot.",
            );
        }
        if snapshot.stage != DebugSessionStage::Running {
            return blocked_memory_summary(
                session_id,
                "Heap snapshots need a running app, and this session is not running.",
            );
        }
        let Some(pid) = snapshot.pid else {
            return blocked_memory_summary(
                session_id,
                "The debuggee process is not available. Wait for the process to start, then take a memory snapshot.",
            );
        };
        let origin_ms = session.origin_ms();
        let relative_ms = now_ms().saturating_sub(origin_ms);
        let summary = self
            .memory_snapshots
            .take_snapshot(session_id, pid, relative_ms);
        // A refused second capture stored nothing, so it gets no timeline entry.
        if summary.snapshot_id == 0 {
            return summary;
        }
        let sink = self.sink();
        let mut detail = match (&summary.error_message, summary.status.as_str()) {
            (Some(error), _) => error.clone(),
            (None, status) => format!(
                "Captured {} objects ({} bytes, status: {status}).",
                summary.total_objects, summary.total_heap_bytes
            ),
        };
        let snapshot_id = summary.snapshot_id;
        if let Some(removed) = summary.removed_snapshot_id {
            detail.push_str(&format!(" Removed snapshot #{removed} to keep the limit."));
        }
        lock(&sink.timeline_store).start_session(session_id, origin_ms);
        sink.output_batcher.record_memory_snapshot_event(
            session_id,
            format!("Memory snapshot #{snapshot_id}"),
            detail,
            (summary.status == "complete").then_some(snapshot_id),
        );
        summary
    }

    pub(crate) fn web_launch_snapshot(&self, session_id: u64) -> Option<DebugWebLaunchSnapshot> {
        self.web_launch.snapshot(session_id)
    }

    pub(crate) fn recheck_web_launch_certificate(
        &self,
        session_id: u64,
    ) -> Option<DebugWebLaunchSnapshot> {
        let current = self.sessions.get_session(session_id).is_some_and(|session| {
            !matches!(
                session.stage(),
                DebugSessionStage::Exited | DebugSessionStage::Failed
            )
        });
        if !current {
            return self.web_launch.snapshot(session_id);
        }
        self.web_launch.recheck_certificate(session_id)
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
            if lock(&self.ended_sessions).contains(&session_id) {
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
        removed_snapshot_id: None,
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
) -> bool {
    if !request.hot_reload_enabled {
        return false;
    }
    let Some(dir) = resolver::resolve_hot_reload_dir(
        request.bundled_hot_reload_dir.as_deref().map(Path::new),
    ) else {
        return false;
    };
    let assembly = Path::new(&request.program_path);
    if !assembly.is_file() {
        return false;
    }
    // Taken now, before the user can edit anything, in case the project cannot
    // be evaluated.
    let fallback_sources = collect_baseline_sources(request);
    let request = request.clone();
    let load = move || {
        let assembly = PathBuf::from(&request.program_path);
        let project = Path::new(&request.project_path);
        if project.extension().is_some_and(|extension| extension == "csproj") && project.is_file() {
            return hot_reload_project::load_project_modules(
                project,
                &assembly,
                &request.configuration,
                request.framework.as_deref(),
            );
        }
        if fallback_sources.is_empty() {
            return Err("no editable project sources were found".to_string());
        }
        Ok(vec![hot_reload::HotReloadModule {
            project_dir: Path::new(&request.working_dir).to_path_buf(),
            assembly_path: std::fs::canonicalize(&assembly).unwrap_or(assembly),
            sources: fallback_sources,
        }])
    };
    match hot_reload.prepare_launch_modules(session_id, &dir, load) {
        Ok(()) => true,
        Err(_) => {
            hot_reload.cleanup_session(session_id);
            false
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
    /// Weak: the manager owns the listener that owns this sink.
    sessions: Weak<DebugSessionManager>,
    memory_snapshots: Arc<MemorySnapshotManager>,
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
    stop_cache: Arc<StopInspectionCache>,
    output_batcher: DebugOutputBatcher,
    web_launch: Arc<WebLaunchManager>,
    /// Ended sessions still kept for review, oldest first.
    ended_sessions: Arc<Mutex<VecDeque<u64>>>,
    finish_lock: Arc<Mutex<()>>,
    telemetry_pids: Arc<Mutex<HashMap<u64, u32>>>,
}

impl DebugEventSink {
    fn handle_lifecycle(self: &Arc<Self>, session: &Arc<DebugSession>, event: SessionLifecycleEvent) {
        let session_id = session.session_id();
        let origin_ms = session.origin_ms();
        lock(&self.timeline_store).start_session(session_id, origin_ms);
        self.telemetry.set_session_origin(session_id, origin_ms);
        match event {
            SessionLifecycleEvent::Registered => self.output_batcher.record_session_start(
                session_id,
                origin_ms,
                session.snapshot().summary_message,
            ),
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
        let elapsed_ms = snapshot.elapsed_since_resume_ms;
        if let Some(elapsed) = elapsed_ms {
            let _ = lock(&self.perftip_tracker)
                .on_stopped_with_elapsed(session_id, elapsed);
        } else {
            let _ = lock(&self.perftip_tracker).on_stopped(session_id, now_ms());
        }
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
        lock(&self.timeline_store).start_session(session_id, session.origin_ms());
        let timeline_event = self.output_batcher.record_stop_timeline_event(
            session_id,
            category,
            title,
            snapshot.summary_message.clone(),
            snapshot.current_file.clone(),
            snapshot.current_line,
            None,
            elapsed_ms,
            Some(stop_generation),
            snapshot.active_thread_id,
        );

        self.spawn_snapshot_capture(
            Arc::clone(session),
            timeline_event.id,
            stop_generation,
            reason,
            elapsed_ms,
        );
        if reason == DebugStopReason::Exception {
            self.spawn_exception_helper(Arc::clone(session), stop_generation);
        }
    }

    #[allow(clippy::too_many_arguments)]
    fn spawn_snapshot_capture(
        self: &Arc<Self>,
        session: Arc<DebugSession>,
        timeline_event_id: u64,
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
                        timeline_event_id,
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
        timeline_event_id: u64,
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
        let thread_id = snapshot.active_thread_id;
        let mut frames = if let Some(thread_id) = thread_id {
            self.stop_cache
                .fetch_call_stack(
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
        // Break All often stops in library code, which has no line or locals:
        // keep those of the nearest user frame, as the live stop shows (#1126).
        let user_frame = (reason == DebugStopReason::Pause && snapshot.current_file.is_none())
            .then(|| {
                frames.iter().find(|frame| {
                    frame.frame_id >= 0
                        && !frame.is_external_code
                        && frame.source_file.is_some()
                        && frame.source_line.is_some()
                })
            })
            .flatten();
        let (source_file, source_line) = match user_frame {
            Some(frame) => (frame.source_file.clone(), frame.source_line),
            None => (snapshot.current_file, snapshot.current_line),
        };
        let frame_id = user_frame
            .map(|frame| frame.frame_id)
            .or(snapshot.active_frame_id)
            .filter(|frame_id| *frame_id >= 0)
            .or_else(|| {
                frames
                    .iter()
                    .map(|frame| frame.frame_id)
                    .find(|frame_id| *frame_id >= 0)
            });
        let variables = frame_id.and_then(|frame_id| {
            self.stop_cache
                .load_variables(
                    session_id,
                    stop_generation,
                    thread_id.unwrap_or(0),
                    frame_id,
                    source_file.as_deref(),
                    source_line.unwrap_or(0),
                    None,
                    &self.change_tracker,
                    &inspector,
                )
                .ok()
        });
        let current = session.snapshot();
        if current.stop_generation != stop_generation
            || current.stage != DebugSessionStage::Paused
        {
            return;
        }
        let history_snapshot = DebugHistoricalSnapshot {
            snapshot_id: 0,
            session_id,
            stop_generation,
            timestamp_ms: now_ms(),
            reason,
            source_file,
            source_line,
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
        let recorded = {
            let mut history = lock(&self.history_store);
            // Resuming wins: never save a capture whose stop has already ended.
            let current = session.snapshot();
            if current.stop_generation != stop_generation
                || current.stage != DebugSessionStage::Paused
            {
                return;
            }
            history.record_stop_snapshot(history_snapshot)
        };
        if recorded.snapshot_id == 0 {
            return;
        }
        {
            let mut timeline = lock(&self.timeline_store);
            for evicted_snapshot_id in &recorded.evicted_snapshot_ids {
                timeline.clear_snapshot_links(session_id, *evicted_snapshot_id);
            }
            timeline.link_snapshot(session_id, timeline_event_id, recorded.snapshot_id);
        }
        crate::events::dispatch(DebugHistoricalSnapshotRecorded {
            session_id,
            snapshot_id: recorded.snapshot_id,
            timeline_event_id,
            navigation_state: recorded.navigation_state,
        });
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
        let frame_id = snapshot
            .active_frame_id
            .unwrap_or(inspection::NO_FRAME_ID);
        let inspector = SessionDapInspector::new(Arc::clone(&session));
        if let Ok(info) = inspection::build_exception_helper(
            session_id,
            stop_generation,
            thread_id,
            frame_id,
            snapshot.current_file.as_deref(),
            snapshot.current_line,
            &|exception_type| {
                lock(&self.exception_settings).is_break_when_thrown_enabled(exception_type)
            },
            &inspector,
        ) && session.stop_generation() == stop_generation
        {
            crate::events::dispatch(info);
        }
    }

    fn on_output(&self, session: &DebugSession, output: DapOutputEvent) {
        let session_id = session.session_id();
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
        if matches!(
            category,
            DebugConsoleCategory::Stdout | DebugConsoleCategory::Stderr
        ) {
            self.web_launch.feed_output(
                session_id,
                category == DebugConsoleCategory::Stderr,
                &output.output,
            );
        }
        let message = output
            .output
            .trim_end_matches(['\r', '\n'])
            .to_string();
        if message.is_empty() {
            return;
        }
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
        self.hot_reload.record_module_event(session_id, &event);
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
        let _finish_guard = lock(&self.finish_lock);
        let session_id = session.session_id();
        if !session.claim_finished() {
            return;
        }
        self.stop_session_services(session_id);
        self.web_launch.finish_session(session_id);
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
        self.output_batcher.flush_all();
        self.retain_ended(session_id);
    }

    /// Keeps the most recently ended sessions for review and evicts older ones.
    fn retain_ended(&self, session_id: u64) {
        let evicted: Vec<u64> = {
            let mut ended = lock(&self.ended_sessions);
            ended.push_back(session_id);
            let excess = ended.len().saturating_sub(RETAINED_ENDED_SESSIONS);
            ended.drain(..excess).collect()
        };
        for session_id in evicted {
            self.evict_session(session_id);
        }
    }

    fn evict_session(&self, session_id: u64) {
        self.output_batcher.evict_session(session_id);
        self.web_launch.evict_session(session_id);
        lock(&self.console_store).evict_session(session_id);
        lock(&self.timeline_store).evict_session(session_id);
        lock(&self.history_store).evict_session(session_id);
        self.telemetry.evict_session(session_id);
        self.profiler.evict_session(session_id);
        self.memory_snapshots.evict_session(session_id);
        if let Some(sessions) = self.sessions.upgrade() {
            sessions.remove_session(session_id);
        }
        crate::events::dispatch(DebugSessionEvicted { session_id });
    }

    fn stop_session_services(&self, session_id: u64) {
        self.telemetry.stop_collector(session_id);
        self.profiler.stop_recording(session_id);
        self.profiler.clear_source_state(session_id);
        self.hot_reload.cleanup_session(session_id);
        lock(&self.perftip_tracker).end_session(session_id);
        self.virtual_variables.clear_session(session_id);
        self.change_tracker.end_session(session_id);
        self.stop_cache.end_session(session_id);
        self.hot_reload.cleanup_session(session_id);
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
        let _ = self.output_batcher.append_console(DebugConsoleEntry {
            session_id,
            seq: 0,
            timestamp_ms: now_ms(),
            category,
            message,
            variables_reference,
            has_children,
            type_name,
        });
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
    ) -> DiagnosticTimelineEvent {
        lock(&self.timeline_store).start_session(session_id, session_origin_ms);
        self.output_batcher.record_timeline_event(
            session_id,
            category,
            title,
            detail,
            source_file,
            source_line,
            snapshot_id,
            elapsed_ms,
        )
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

#[cfg(test)]
mod stop_inspection_tests {
    use super::*;
    use crate::debug::dap::DapClient;
    use crate::events::{Event, subscribe, unsubscribe};
    use serde_json::{Value, json};
    use std::fs;
    use std::io::{Read, Write, pipe};
    use std::thread;
    use std::time::{Duration, Instant, SystemTime, UNIX_EPOCH};

    fn test_lock() -> std::sync::MutexGuard<'static, ()> {
        super::output::debug_test_lock()
    }

    fn write_frame(writer: &Arc<Mutex<Box<dyn Write + Send>>>, value: &Value) {
        let body = serde_json::to_vec(value).unwrap();
        let mut writer = writer.lock().unwrap();
        let _ = write!(writer, "Content-Length: {}\r\n\r\n", body.len());
        let _ = writer.write_all(&body);
        let _ = writer.flush();
    }

    fn read_frame(reader: &mut impl Read) -> Option<Value> {
        let mut header = Vec::new();
        let mut byte = [0u8; 1];
        loop {
            match reader.read(&mut byte) {
                Ok(0) => return None,
                Ok(_) => {
                    header.push(byte[0]);
                    if header.ends_with(b"\r\n\r\n") || header.ends_with(b"\n\n") {
                        break;
                    }
                }
                Err(error) if error.kind() == std::io::ErrorKind::Interrupted => continue,
                Err(_) => return None,
            }
        }
        let text = String::from_utf8_lossy(&header);
        let length = text.lines().find_map(|line| {
            let (key, value) = line.split_once(':')?;
            if key.trim().eq_ignore_ascii_case("content-length") {
                value.trim().parse::<usize>().ok()
            } else {
                None
            }
        })?;
        let mut body = vec![0u8; length];
        reader.read_exact(&mut body).ok()?;
        serde_json::from_slice(&body).ok()
    }

    fn response(request: &Value, body: Value) -> Value {
        json!({
            "seq": request.get("seq").and_then(Value::as_i64).unwrap_or(1) + 1000,
            "type": "response",
            "request_seq": request["seq"],
            "success": true,
            "command": request["command"],
            "body": body,
        })
    }

    struct MockDapModel {
        source_file: String,
        line: i64,
        frame_id: i64,
        x_value: String,
        hold_variables: bool,
        supports_mink_hot_reload: bool,
    }

    struct MockDapServer {
        writer: Arc<Mutex<Box<dyn Write + Send>>>,
        model: Arc<Mutex<MockDapModel>>,
        requests: Arc<Mutex<Vec<Value>>>,
        pending_variables: Arc<Mutex<Option<Value>>>,
    }

    impl MockDapServer {
        fn spawn(source_file: &str) -> (Self, DapClient) {
            let (client_reader, server_writer) = pipe().expect("pipe");
            let (mut server_reader, client_writer) = pipe().expect("pipe");
            let writer: Arc<Mutex<Box<dyn Write + Send>>> =
                Arc::new(Mutex::new(Box::new(server_writer)));
            let model = Arc::new(Mutex::new(MockDapModel {
                source_file: source_file.to_string(),
                line: 1,
                frame_id: 100,
                x_value: "100".to_string(),
                hold_variables: false,
                supports_mink_hot_reload: false,
            }));
            let requests = Arc::new(Mutex::new(Vec::new()));
            let pending_variables = Arc::new(Mutex::new(None));
            let server = Self {
                writer: Arc::clone(&writer),
                model: Arc::clone(&model),
                requests: Arc::clone(&requests),
                pending_variables: Arc::clone(&pending_variables),
            };
            let writer_thread = Arc::clone(&writer);
            let model_thread = Arc::clone(&model);
            let requests_thread = Arc::clone(&requests);
            let pending_thread = Arc::clone(&pending_variables);
            thread::spawn(move || {
                while let Some(request) = read_frame(&mut server_reader) {
                    requests_thread.lock().unwrap().push(request.clone());
                    let command = request["command"].as_str().unwrap_or("");
                    match command {
                        "initialize" => {
                            let supports_mink_hot_reload = model_thread
                                .lock()
                                .unwrap()
                                .supports_mink_hot_reload;
                            let caps = json!({
                                "supportsConfigurationDoneRequest": true,
                                "supportsFunctionBreakpoints": true,
                                "supportsConditionalBreakpoints": true,
                                "supportsExceptionInfoRequest": true,
                                "supportsSetVariable": true,
                                "supportsEvaluateForHovers": true,
                                "supportsMinkHotReload": supports_mink_hot_reload,
                            });
                            write_frame(&writer_thread, &response(&request, json!({"capabilities": caps})));
                            write_frame(
                                &writer_thread,
                                &json!({"seq": 900000, "type": "event", "event": "initialized", "body": {}}),
                            );
                        }
                        "launch" | "configurationDone" | "continue" | "next" | "stepIn"
                        | "stepOut" | "pause" | "disconnect" => {
                            let body = if command == "continue" {
                                json!({"allThreadsContinued": true})
                            } else {
                                json!({})
                            };
                            write_frame(&writer_thread, &response(&request, body));
                        }
                        "setBreakpoints" | "setFunctionBreakpoints" | "setExceptionBreakpoints" => {
                            write_frame(&writer_thread, &response(&request, json!({"breakpoints": []})));
                        }
                        "threads" => write_frame(
                            &writer_thread,
                            &response(&request, json!({"threads": [{"id": 1, "name": "Main Thread"}]})),
                        ),
                        "stackTrace" => {
                            let model = model_thread.lock().unwrap();
                            let frames = if model.line <= 0 {
                                Vec::new()
                            } else {
                                vec![json!({
                                    "id": model.frame_id,
                                    "name": "Program.Main()",
                                    "line": model.line,
                                    "column": 1,
                                    "source": {"path": model.source_file, "name": "Program.cs"}
                                })]
                            };
                            write_frame(
                                &writer_thread,
                                &response(&request, json!({"stackFrames": frames})),
                            );
                        }
                        "scopes" => write_frame(
                            &writer_thread,
                            &response(
                                &request,
                                json!({"scopes": [{"name": "Locals", "variablesReference": 100, "expensive": false}]}),
                            ),
                        ),
                        "variables" => {
                            let hold = model_thread.lock().unwrap().hold_variables;
                            if hold {
                                *pending_thread.lock().unwrap() = Some(request.clone());
                                continue;
                            }
                            let x_value = model_thread.lock().unwrap().x_value.clone();
                            write_frame(
                                &writer_thread,
                                &response(
                                    &request,
                                    json!({"variables": [{"name": "x", "value": x_value, "type": "int", "variablesReference": 0}]}),
                                ),
                            );
                        }
                        "setVariable" => {
                            let name = request["arguments"]["name"].as_str().unwrap_or("");
                            let value = request["arguments"]["value"].as_str().unwrap_or("");
                            if name == "x" {
                                model_thread.lock().unwrap().x_value = value.to_string();
                            }
                            write_frame(
                                &writer_thread,
                                &response(
                                    &request,
                                    json!({"value": value, "type": "int", "variablesReference": 0}),
                                ),
                            );
                        }
                        "evaluate" => write_frame(
                            &writer_thread,
                            &response(&request, json!({"result": "0", "type": "int", "variablesReference": 0})),
                        ),
                        _ => write_frame(&writer_thread, &response(&request, json!({}))),
                    }
                }
            });
            let client = DapClient::from_streams(client_reader, client_writer);
            (server, client)
        }

        fn emit_stopped(&self, line: i64) {
            self.model.lock().unwrap().line = line;
            write_frame(
                &self.writer,
                &json!({
                    "seq": 900001,
                    "type": "event",
                    "event": "stopped",
                    "body": {"reason": "breakpoint", "threadId": 1, "allThreadsStopped": true},
                }),
            );
        }

        fn release_pending_variables(&self) {
            let Some(request) = self.pending_variables.lock().unwrap().take() else {
                panic!("no pending variables request");
            };
            let x_value = self.model.lock().unwrap().x_value.clone();
            write_frame(
                &self.writer,
                &response(
                    &request,
                    json!({"variables": [{"name": "x", "value": x_value, "type": "int", "variablesReference": 0}]}),
                ),
            );
        }

        fn wait_pending_variables(&self, timeout: Duration) {
            let deadline = Instant::now() + timeout;
            while Instant::now() < deadline {
                if self.pending_variables.lock().unwrap().is_some() {
                    return;
                }
                thread::sleep(Duration::from_millis(5));
            }
            panic!("timed out waiting for held variables request");
        }

        fn emit_output(&self, category: &str, output: &str) {
            write_frame(
                &self.writer,
                &json!({
                    "seq": 900002,
                    "type": "event",
                    "event": "output",
                    "body": {"category": category, "output": output},
                }),
            );
        }

        fn count(&self, command: &str) -> usize {
            self.requests
                .lock()
                .unwrap()
                .iter()
                .filter(|request| request["command"] == command)
                .count()
        }

        fn full_stack_trace_count(&self) -> usize {
            self.requests
                .lock()
                .unwrap()
                .iter()
                .filter(|request| {
                    request["command"] == "stackTrace"
                        && request["arguments"].get("levels").is_none()
                })
                .count()
        }
    }

    fn launch_request(workspace: &Path) -> DebugLaunchRequest {
        DebugLaunchRequest {
            project_path: workspace.join("App.csproj").to_string_lossy().into_owned(),
            target_path: workspace.join("App.csproj").to_string_lossy().into_owned(),
            program_path: workspace.join("App.dll").to_string_lossy().into_owned(),
            working_dir: workspace.to_string_lossy().into_owned(),
            args: Vec::new(),
            env: Vec::new(),
            configuration: "Debug".to_string(),
            framework: None,
            profile_name: None,
            stop_at_entry: false,
            just_my_code: true,
            step_over_properties_and_operators: true,
            hot_reload_enabled: false,
            diagnostic_tools_enabled: false,
            bundled_debugger_dir: None,
            bundled_hot_reload_dir: None,
            application_input: false,
            application_url: None,
            launch_browser: false,
            launch_url: None,
        }
    }

    fn start_state(server: &MockDapServer, client: DapClient) -> (DebugState, u64) {
        let nanos = SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .map(|duration| duration.as_nanos())
            .unwrap_or(0);
        let root = std::env::temp_dir().join(format!(
            "mink-stop-inspection-{}-{nanos}",
            std::process::id()
        ));
        let workspace = root.join("workspace");
        let storage = root.join("storage");
        fs::create_dir_all(&workspace).unwrap();
        let source = workspace.join("Program.cs");
        fs::write(&source, "class Program {}\n").unwrap();
        server.model.lock().unwrap().source_file = source.to_string_lossy().into_owned();
        let state = DebugState::new(
            workspace.to_string_lossy().into_owned(),
            storage,
        );
        let queue = Mutex::new(vec![client]);
        state.sessions.set_launch_launcher(move |_request, _cwd| {
            queue
                .lock()
                .unwrap()
                .pop()
                .ok_or_else(|| "mock client unavailable".to_string())
        });
        let result = state.launch(launch_request(&workspace));
        assert!(result.started, "launch failed: {}", result.message);
        let session_id = result.session_id.expect("session id");
        let session = state.sessions.get_session(session_id).unwrap();
        assert!(
            session
                .wait_for_snapshot(|snapshot| snapshot.stage == DebugSessionStage::Running, Duration::from_secs(3))
                .is_some(),
            "session did not reach Running"
        );
        (state, session_id)
    }

    fn wait_until(timeout: Duration, mut predicate: impl FnMut() -> bool) {
        let deadline = Instant::now() + timeout;
        while Instant::now() < deadline {
            if predicate() {
                return;
            }
            thread::sleep(Duration::from_millis(5));
        }
        assert!(predicate(), "timed out waiting for condition");
    }

    #[test]
    fn timeline_stop_elapsed_matches_session_snapshot_duration() {
        let _guard = test_lock();
        let (server, client) = MockDapServer::spawn("");
        let (state, session_id) = start_state(&server, client);
        let session = state.sessions.get_session(session_id).unwrap();
        // Force the tracker's separate wall clock far out of sync with the
        // session's monotonic elapsed clock; the timeline must still use the
        // duration reported by the session snapshot.
        lock(&state.perftip_tracker).on_resumed(
            session_id,
            crate::debug::history::now_ms().saturating_sub(60_000),
        );
        server.emit_stopped(1);
        let snapshot = session
            .wait_for_snapshot(
                |snapshot| snapshot.stage == DebugSessionStage::Paused,
                Duration::from_secs(3),
            )
            .expect("session did not pause");
        wait_until(Duration::from_secs(3), || {
            lock(&state.timeline_store)
                .query(session_id, None, None, None)
                .events
                .iter()
                .any(|event| event.stop_generation == Some(snapshot.stop_generation))
        });
        let timeline = lock(&state.timeline_store).query(session_id, None, None, None);
        let stop_event = timeline
            .events
            .iter()
            .find(|event| event.stop_generation == Some(snapshot.stop_generation))
            .expect("stop timeline event");
        assert_eq!(
            stop_event.elapsed_ms, snapshot.elapsed_since_resume_ms,
            "timeline duration must match the session snapshot/PerfTip"
        );
        assert_eq!(
            lock(&state.perftip_tracker).last_elapsed_ms(session_id),
            snapshot.elapsed_since_resume_ms,
            "PerfTip tracker duration must match the session snapshot"
        );
        wait_until(Duration::from_secs(3), || {
            !lock(&state.history_store).list_snapshots(session_id).is_empty()
        });
        let snapshots = lock(&state.history_store).list_snapshots(session_id);
        assert_eq!(
            snapshots[0].elapsed_ms, snapshot.elapsed_since_resume_ms,
            "historical stop duration must match the session snapshot"
        );
        drop(state);
    }

    #[test]
    fn launch_and_attach_each_log_one_session_start_at_the_origin() {
        let _guard = test_lock();
        let (server, client) = MockDapServer::spawn("");
        let (state, launched) = start_state(&server, client);
        let (_attach_server, attach_client) = MockDapServer::spawn("");
        let queue = Mutex::new(vec![attach_client]);
        state.sessions.set_attach_launcher(move |_request, _cwd| {
            queue
                .lock()
                .unwrap()
                .pop()
                .ok_or_else(|| "mock client unavailable".to_string())
        });
        let attached = state.attach(DebugAttachRequest {
            pid: std::process::id(),
            process_name: None,
            just_my_code: true,
            step_over_properties_and_operators: true,
            diagnostic_tools_enabled: false,
            bundled_debugger_dir: None,
        });
        assert!(attached.started, "attach failed: {}", attached.message);

        for session_id in [launched, attached.session_id.unwrap()] {
            let timeline = lock(&state.timeline_store).query(session_id, None, None, None);
            let starts: Vec<_> = timeline
                .events
                .iter()
                .filter(|event| event.title == "Debug session started")
                .collect();
            assert_eq!(starts.len(), 1);
            assert_eq!(starts[0].relative_ms, 0);
            assert_eq!(starts[0].category, DiagnosticEventCategory::Lifecycle);
        }
    }

    #[test]
    fn fast_continue_and_step_discard_pending_capture_without_linked_event() {
        let _guard = test_lock();
        for command in ["continue", "step"] {
            let (server, client) = MockDapServer::spawn("");
            let (state, session_id) = start_state(&server, client);
            let recorded_events = Arc::new(Mutex::new(Vec::<Event>::new()));
            let capture = Arc::clone(&recorded_events);
            let subscription = subscribe(move |event| {
                if let Event::DebugHistoricalSnapshotRecorded(recorded) = event
                    && recorded.session_id == session_id
                {
                    capture.lock().unwrap().push(event.clone());
                }
            });
            server.model.lock().unwrap().hold_variables = true;
            server.emit_stopped(1);
            let session = state.sessions.get_session(session_id).unwrap();
            assert!(
                session
                    .wait_for_snapshot(
                        |snapshot| snapshot.stage == DebugSessionStage::Paused,
                        Duration::from_secs(3)
                    )
                    .is_some(),
                "{command}: session did not pause"
            );
            server.wait_pending_variables(Duration::from_secs(3));
            let timeline = lock(&state.timeline_store).query(session_id, None, None, None);
            // The session start event, then the stop.
            assert_eq!(timeline.events.len(), 2);
            let stop_event_id = timeline.events[1].id;
            assert_eq!(timeline.events[1].snapshot_id, None);

            let resumed = if command == "continue" {
                state.sessions.continue_session(session_id).unwrap()
            } else {
                state.sessions.step_over(session_id).unwrap()
            };
            assert!(resumed, "{command}: resume command was rejected");
            assert!(
                state
                    .sessions
                    .get_session(session_id)
                    .unwrap()
                    .wait_for_snapshot(
                        |snapshot| snapshot.stage == DebugSessionStage::Running,
                        Duration::from_secs(2)
                    )
                    .is_some(),
                "{command}: session did not return to Running before capture finished"
            );
            server.release_pending_variables();
            thread::sleep(Duration::from_millis(150));
            let snapshots = lock(&state.history_store).list_snapshots(session_id);
            assert!(snapshots.is_empty(), "{command}: stale capture was saved");
            let timeline = lock(&state.timeline_store).query(session_id, None, None, None);
            assert_eq!(
                timeline
                    .events
                    .iter()
                    .find(|event| event.id == stop_event_id)
                    .unwrap()
                    .snapshot_id,
                None,
                "{command}: stop event must stay unlinked"
            );
            assert!(
                recorded_events.lock().unwrap().is_empty(),
                "{command}: no recorded event for discarded capture"
            );
            unsubscribe(subscription);
            drop(state);
        }
    }

    #[test]
    fn capture_announces_linked_snapshot_evicts_links_and_shares_live_reads() {
        let _guard = test_lock();
        let (server, client) = MockDapServer::spawn("");
        let (state, session_id) = start_state(&server, client);
        lock(&state.history_store).set_budget(2);
        let recorded_events = Arc::new(Mutex::new(Vec::<Event>::new()));
        let capture = Arc::clone(&recorded_events);
        let subscription = subscribe(move |event| {
            if let Event::DebugHistoricalSnapshotRecorded(recorded) = event
                && recorded.session_id == session_id
            {
                capture.lock().unwrap().push(event.clone());
            }
        });
        let recorded = || recorded_events.lock().unwrap().clone();

        server.emit_stopped(1);
        wait_until(Duration::from_secs(3), || !recorded().is_empty());
        let first = recorded();
        let Event::DebugHistoricalSnapshotRecorded(first_event) = &first[0] else {
            unreachable!();
        };
        assert_eq!(first_event.snapshot_id, 1);
        assert_eq!(first_event.navigation_state.total_snapshots, 1);
        let timeline = lock(&state.timeline_store).query(session_id, None, None, None);
        let first_stop = timeline
            .events
            .iter()
            .find(|event| event.id == first_event.timeline_event_id)
            .unwrap()
            .clone();
        assert_eq!(first_stop.snapshot_id, Some(1));
        assert!(first_stop.stop_generation.is_some());
        let snapshots = lock(&state.history_store).list_snapshots(session_id);
        assert_eq!(snapshots.len(), 1);
        assert_eq!(snapshots[0].snapshot_id, 1);
        assert_eq!(snapshots[0].locals[0].value, "100");
        assert!(!snapshots[0].locals[0].changed);

        // Second stop: change x and DAP frame id; live read shares the capture.
        assert!(state.sessions.continue_session(session_id).unwrap());
        let session = state.sessions.get_session(session_id).unwrap();
        assert!(session
            .wait_for_snapshot(|snapshot| snapshot.stage == DebugSessionStage::Running, Duration::from_secs(2))
            .is_some());
        {
            let mut model = server.model.lock().unwrap();
            model.x_value = "130".to_string();
            model.frame_id = 200;
            model.line = 1;
        }
        server.emit_stopped(1);
        wait_until(Duration::from_secs(3), || recorded().len() >= 2);
        let timeline = lock(&state.timeline_store).query(session_id, None, None, None);
        let second_stop = timeline
            .events
            .iter()
            .filter(|event| event.snapshot_id == Some(2))
            .find(|event| event.id != first_stop.id)
            .unwrap()
            .clone();
        assert_eq!(second_stop.category, DiagnosticEventCategory::Breakpoint);
        assert!(second_stop.stop_generation > first_stop.stop_generation);
        let snapshots = lock(&state.history_store).list_snapshots(session_id);
        let second_snapshot = snapshots.iter().find(|s| s.snapshot_id == 2).unwrap().clone();
        assert_eq!(second_snapshot.locals[0].value, "130");
        assert!(second_snapshot.locals[0].changed);

        let snapshot = session.snapshot();
        let thread_id = snapshot.active_thread_id.unwrap();
        let frame_id = snapshot.active_frame_id.unwrap();
        let inspector = SessionDapInspector::new(Arc::clone(&session));
        let live = state
            .stop_cache
            .load_variables(
                session_id,
                snapshot.stop_generation,
                thread_id,
                frame_id,
                snapshot.current_file.as_deref(),
                snapshot.current_line.unwrap_or(0),
                None,
                &state.change_tracker,
                &inspector,
            )
            .unwrap();
        assert_eq!(live.locals[0].value, "130");
        assert!(live.locals[0].changed);
        assert_eq!(live.locals, second_snapshot.locals);
        assert_eq!(live.autos, second_snapshot.autos);
        assert_eq!(server.full_stack_trace_count(), 2);
        assert_eq!(server.count("scopes"), 2);
        assert_eq!(server.count("variables"), 2);

        // Set Value must invalidate the cached stop; the next read reloads the
        // adapter value while keeping the earlier-stop change baseline.
        let set = crate::debug::inspection::set_variable_value(
            session_id,
            snapshot.stop_generation,
            100,
            "x",
            "140",
            &inspector,
        )
        .expect("set variable");
        assert_eq!(set.value, "140");
        state.virtual_variables.invalidate_values(session_id);
        state
            .stop_cache
            .invalidate_stop(session_id, snapshot.stop_generation);
        let reread = state
            .stop_cache
            .load_variables(
                session_id,
                snapshot.stop_generation,
                thread_id,
                frame_id,
                snapshot.current_file.as_deref(),
                snapshot.current_line.unwrap_or(0),
                None,
                &state.change_tracker,
                &inspector,
            )
            .unwrap();
        assert_eq!(reread.locals[0].value, "140");
        assert!(reread.locals[0].changed, "changed compares to earlier stop");

        // Third stop evicts snapshot 1 and clears its timeline link.
        assert!(state.sessions.continue_session(session_id).unwrap());
        assert!(session
            .wait_for_snapshot(|snapshot| snapshot.stage == DebugSessionStage::Running, Duration::from_secs(2))
            .is_some());
        {
            let mut model = server.model.lock().unwrap();
            model.x_value = "140".to_string();
            model.frame_id = 300;
            model.line = 1;
        }
        server.emit_stopped(1);
        wait_until(Duration::from_secs(3), || recorded().len() >= 3);
        let third = recorded();
        let Event::DebugHistoricalSnapshotRecorded(third_event) = &third[2] else {
            unreachable!();
        };
        assert_eq!(third_event.snapshot_id, 3);
        assert_eq!(third_event.navigation_state.total_snapshots, 2);
        assert_eq!(third_event.navigation_state.evicted_count, 1);
        let retained: Vec<u64> = lock(&state.history_store)
            .list_snapshots(session_id)
            .iter()
            .map(|snapshot| snapshot.snapshot_id)
            .collect();
        assert_eq!(retained, vec![2, 3]);
        let timeline = lock(&state.timeline_store).query(session_id, None, None, None);
        assert_eq!(
            timeline
                .events
                .iter()
                .find(|event| event.id == first_event.timeline_event_id)
                .unwrap()
                .snapshot_id,
            None,
            "evicted snapshot link must be cleared"
        );
        assert!(timeline.events.iter().any(|event| event.snapshot_id == Some(3)));
        unsubscribe(subscription);
        drop(state);
    }

    fn start_many(count: usize) -> (DebugState, PathBuf, Vec<MockDapServer>) {
        let nanos = SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .map(|duration| duration.as_nanos())
            .unwrap_or(0);
        let root = std::env::temp_dir().join(format!(
            "mink-session-cleanup-{}-{nanos}",
            std::process::id()
        ));
        let workspace = root.join("workspace");
        fs::create_dir_all(&workspace).unwrap();
        let mut servers = Vec::new();
        let mut clients = Vec::new();
        for _ in 0..count {
            let (server, client) = MockDapServer::spawn("");
            servers.push(server);
            clients.push(client);
        }
        clients.reverse();
        let state = DebugState::new(
            workspace.to_string_lossy().into_owned(),
            root.join("storage"),
        );
        let queue = Mutex::new(clients);
        state.sessions.set_launch_launcher(move |_request, _cwd| {
            queue
                .lock()
                .unwrap()
                .pop()
                .ok_or_else(|| "mock client unavailable".to_string())
        });
        (state, workspace, servers)
    }

    #[test]
    fn memory_snapshot_is_refused_while_paused_and_linked_events_name_it() {
        let _lock = test_lock();
        let (server, client) = MockDapServer::spawn("Program.cs");
        let (state, session_id) = start_state(&server, client);
        server.emit_stopped(1);
        let session = state.sessions.get_session(session_id).unwrap();
        assert!(session.wait_for_snapshot(
            |snapshot| snapshot.stage == DebugSessionStage::Paused,
            Duration::from_secs(3)
        )
        .is_some());

        let refused = state.take_memory_snapshot(session_id);
        assert_eq!((refused.snapshot_id, refused.status.as_str()), (0, "blocked"));
        assert_eq!(
            refused.error_message.as_deref(),
            Some("Heap snapshots need a running app. Continue, then choose Take Snapshot.")
        );
        assert!(state.memory_snapshots.list_snapshots(session_id).is_empty());

        let sink = state.sink();
        sink.output_batcher.record_memory_snapshot_event(
            session_id,
            "Memory snapshot #4".to_string(),
            String::new(),
            Some(4),
        );
        let events = lock(&state.timeline_store)
            .query(session_id, None, None, None)
            .events;
        // The stop's own event may be recorded after this one (#992).
        let linked = events
            .iter()
            .find(|event| event.memory_snapshot_id == Some(4))
            .expect("memory snapshot event");
        assert_eq!(linked.snapshot_id, None);
    }

    fn launch_running(state: &DebugState, workspace: &Path) -> u64 {
        let result = state.launch(launch_request(workspace));
        assert!(result.started, "launch failed: {}", result.message);
        let session_id = result.session_id.expect("session id");
        assert!(
            state
                .sessions
                .get_session(session_id)
                .unwrap()
                .wait_for_snapshot(
                    |snapshot| snapshot.stage == DebugSessionStage::Running,
                    Duration::from_secs(3)
                )
                .is_some()
        );
        session_id
    }

    fn holds_anything(state: &DebugState, session_id: u64) -> bool {
        state.sessions.get_session(session_id).is_some()
            || !lock(&state.console_store)
                .query(session_id, None, None)
                .is_empty()
            || !lock(&state.timeline_store)
                .query(session_id, None, None, None)
                .events
                .is_empty()
            || !lock(&state.history_store)
                .list_snapshots(session_id)
                .is_empty()
    }

    #[test]
    fn fifty_cycles_retain_one_ended_session_and_ignore_late_writes() {
        let _guard = test_lock();
        let (state, workspace, _servers) = start_many(50);
        let mut ids = Vec::new();
        for _ in 0..50 {
            let session_id = launch_running(&state, &workspace);
            state.stop(session_id);
            ids.push(session_id);
        }
        let (last, evicted) = ids.split_last().unwrap();
        assert!(state.sessions.get_session(*last).is_some());
        assert!(holds_anything(&state, *last), "ended session stays readable");
        assert!(evicted.iter().all(|id| !holds_anything(&state, *id)));

        let gone = evicted[0];
        let sink = state.sink();
        sink.append_console(
            gone,
            DebugConsoleCategory::Module,
            "late".to_string(),
            0,
            false,
            None,
        );
        sink.record_timeline(
            gone,
            0,
            DiagnosticEventCategory::Lifecycle,
            "late",
            "late",
            None,
            None,
            None,
            None,
        );
        let late = state
            .memory_snapshots
            .take_snapshot_with(gone, 1, 0, || Ok((Vec::new(), Vec::new(), Vec::new())));
        assert_eq!(late.snapshot_id, 0);
        assert!(state.memory_snapshots.list_snapshots(gone).is_empty());
        assert!(!holds_anything(&state, gone));
    }

    #[test]
    fn running_sessions_survive_another_ending() {
        let _guard = test_lock();
        let (state, workspace, _servers) = start_many(3);
        let first = launch_running(&state, &workspace);
        let second = launch_running(&state, &workspace);
        let third = launch_running(&state, &workspace);

        state.stop(first);
        assert!(state.sessions.get_session(first).is_some());
        state.stop(second);
        assert!(state.sessions.get_session(first).is_none());
        assert!(state.sessions.get_session(second).is_some());
        assert_eq!(
            state.sessions.get_session(third).unwrap().snapshot().stage,
            DebugSessionStage::Running
        );
    }
    #[test]
    fn hot_reload_adapter_command_timeout_maps_to_unknown() {
        let timeout = DebugState::hot_reload_transport_error(DapError::RequestFailed {
            command: "minkApplyDeltas".to_string(),
            message: "Command execution timed out.".to_string(),
        });
        assert!(
            matches!(timeout, HotReloadTransportError::Unknown(ref detail) if detail.contains("Command execution timed out.")),
            "{timeout:?}"
        );
        let rejected = DebugState::hot_reload_transport_error(DapError::RequestFailed {
            command: "minkApplyDeltas".to_string(),
            message: "bad arguments".to_string(),
        });
        assert_eq!(
            rejected,
            HotReloadTransportError::Rejected("bad arguments".to_string())
        );
    }

    #[test]
    fn hot_reload_apply_response_parses_resumed_and_message() {
        let missing = json!({
            "codeApplied": true,
            "symbolsApplied": true,
            "handlersRun": true,
        });
        let parsed = DebugState::parse_hot_reload_apply_response(&missing).unwrap();
        assert!(parsed.resumed);
        assert!(parsed.message.is_none());

        let stopped = json!({
            "codeApplied": true,
            "symbolsApplied": true,
            "handlersRun": true,
            "resumed": false,
            "message": "the application could not be resumed (0x80004005)",
        });
        let parsed = DebugState::parse_hot_reload_apply_response(&stopped).unwrap();
        assert!(!parsed.resumed);
        assert_eq!(
            parsed.message.as_deref(),
            Some("the application could not be resumed (0x80004005)")
        );

        let invalid = json!({
            "codeApplied": true,
            "symbolsApplied": true,
            "handlersRun": true,
            "resumed": "no",
        });
        assert!(matches!(
            DebugState::parse_hot_reload_apply_response(&invalid),
            Err(HotReloadTransportError::Unknown(_))
        ));

        let rejected = json!({
            "codeApplied": false,
            "symbolsApplied": false,
            "handlersRun": false,
            "message": "the module is not loaded with symbols",
        });
        assert_eq!(
            DebugState::parse_hot_reload_apply_response(&rejected).unwrap_err(),
            HotReloadTransportError::Rejected("the module is not loaded with symbols".to_string())
        );
    }

    #[test]
    fn hot_reload_paused_refresh_refetches_stack_and_variables_and_emits_session_update() {
        let _guard = test_lock();
        let (server, client) = MockDapServer::spawn("");
        let (state, session_id) = start_state(&server, client);
        server.emit_stopped(1);
        let session = state.sessions.get_session(session_id).unwrap();
        assert!(
            session
                .wait_for_snapshot(
                    |snapshot| snapshot.stage == DebugSessionStage::Paused,
                    Duration::from_secs(3)
                )
                .is_some(),
            "session did not pause"
        );
        wait_until(Duration::from_secs(3), || {
            lock(&state.history_store).list_snapshots(session_id).len() == 1
        });
        let baseline_full_stacks = server.full_stack_trace_count();
        let baseline_variables = server.count("variables");
        let paused = session.snapshot();
        let old_stop_generation = paused.stop_generation;
        let thread_id = paused.active_thread_id.expect("active thread");
        assert_eq!(paused.active_frame_id, Some(100));

        {
            let mut model = server.model.lock().unwrap();
            model.x_value = "200".to_string();
            model.frame_id = 200;
        }
        let updates = Arc::new(Mutex::new(Vec::<DebugSessionSnapshot>::new()));
        let capture = Arc::clone(&updates);
        let subscription = subscribe(move |event| {
            if let Event::DebugSessionUpdated(snapshot) = event
                && snapshot.session_id == session_id
            {
                capture.lock().unwrap().push(snapshot.clone());
            }
        });

        let refreshed = state
            .refresh_paused_stop_after_hot_reload(session_id)
            .expect("paused session should refresh");
        assert_eq!(refreshed.stage, DebugSessionStage::Paused);
        assert_eq!(refreshed.stop_generation, old_stop_generation + 1);
        assert_eq!(refreshed.active_thread_id, Some(thread_id));
        assert_eq!(refreshed.active_frame_id, Some(200));
        wait_until(Duration::from_secs(2), || {
            updates
                .lock()
                .unwrap()
                .iter()
                .any(|snapshot| snapshot.stop_generation == old_stop_generation + 1)
        });
        assert_eq!(server.full_stack_trace_count(), baseline_full_stacks + 1);
        assert_eq!(server.count("variables"), baseline_variables + 1);

        // The UI's post-refresh reads reuse the freshly fetched raw stack and
        // variables for the new stop generation without another adapter request.
        let inspector = SessionDapInspector::new(Arc::clone(&session));
        let frames = state
            .stop_cache
            .fetch_call_stack(
                session_id,
                refreshed.stop_generation,
                thread_id,
                Path::new(&state.workspace_path),
                true,
                false,
                &inspector,
            )
            .expect("fresh call stack");
        assert_eq!(frames[0].frame_id, 200);
        let variables = state
            .stop_cache
            .load_variables(
                session_id,
                refreshed.stop_generation,
                thread_id,
                200,
                refreshed.current_file.as_deref(),
                refreshed.current_line.unwrap_or(0),
                None,
                &state.change_tracker,
                &inspector,
            )
            .expect("fresh variables");
        assert_eq!(variables.locals[0].value, "200");
        assert_eq!(server.full_stack_trace_count(), baseline_full_stacks + 1);
        assert_eq!(server.count("variables"), baseline_variables + 1);
        unsubscribe(subscription);
        drop(state);
    }

    #[test]
    fn hot_reload_paused_session_reaches_apply_validation_without_resume() {
        let _guard = test_lock();
        let (server, client) = MockDapServer::spawn("");
        server.model.lock().unwrap().supports_mink_hot_reload = true;
        let (state, session_id) = start_state(&server, client);
        let nanos = SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .map(|duration| duration.as_nanos())
            .unwrap_or(0);
        let root = std::env::temp_dir().join(format!(
            "mink-hr-paused-apply-{}-{nanos}",
            std::process::id()
        ));
        let hot_reload_dir = root.join("hot-reload");
        fs::create_dir_all(&hot_reload_dir).unwrap();
        fs::write(hot_reload_dir.join("MinkHotReloadDelta.dll"), b"delta").unwrap();
        let baseline = root.join("App.dll");
        fs::write(&baseline, b"not a managed assembly").unwrap();
        let source = root.join("Program.cs");
        fs::write(&source, "class Program { static void Main() {} }\n").unwrap();
        let source_string = fs::canonicalize(&source)
            .unwrap_or(source)
            .to_string_lossy()
            .into_owned();
        state
            .hot_reload
            .prepare_launch_environment(
                session_id,
                &hot_reload_dir,
                &baseline,
                vec![HotReloadSourceFile::new(
                    source_string.clone(),
                    "class Program { static void Main() {} }\n",
                )],
            )
            .expect("prepare hot reload session");
        server.emit_stopped(1);
        let session = state.sessions.get_session(session_id).unwrap();
        assert!(
            session
                .wait_for_snapshot(
                    |snapshot| snapshot.stage == DebugSessionStage::Paused,
                    Duration::from_secs(3)
                )
                .is_some(),
            "session did not pause"
        );
        let result = state.apply_hot_reload(
            session_id,
            vec![DebugEnvVar {
                key: source_string,
                value: "class Program { static void Main() { } }\n".to_string(),
            }],
        );
        assert_eq!(result.outcome, HotReloadApplyOutcome::Rejected);
        assert_ne!(result.outcome, HotReloadApplyOutcome::RunningRequired);
        assert!(result
            .summary
            .to_lowercase()
            .contains("module version id"), "{}", result.summary);
        state.hot_reload.cleanup_session(session_id);
        drop(state);
        let _ = fs::remove_dir_all(&root);
    }

    #[test]
    fn hot_reload_paused_session_reports_unsupported_adapter_without_io() {
        let _guard = test_lock();
        let (server, client) = MockDapServer::spawn("");
        let (state, session_id) = start_state(&server, client);
        let events = Arc::new(Mutex::new(Vec::<Event>::new()));
        let captured = Arc::clone(&events);
        let subscription = subscribe(move |event| {
            if let Event::DebugHotReloadUpdated(result) = event
                && result.session_id == session_id
            {
                captured
                    .lock()
                    .unwrap_or_else(|poisoned| poisoned.into_inner())
                    .push(event.clone());
            }
        });
        server.emit_stopped(1);
        let session = state.sessions.get_session(session_id).unwrap();
        assert!(
            session
                .wait_for_snapshot(
                    |snapshot| snapshot.stage == DebugSessionStage::Paused,
                    Duration::from_secs(3)
                )
                .is_some(),
            "session did not pause"
        );
        assert!(!session.snapshot().hot_reload_supported);
        for _ in 0..3 {
            let started = Instant::now();
            let result = state.apply_hot_reload(
                session_id,
                vec![DebugEnvVar {
                    key: "/tmp/Program.cs".to_string(),
                    value: "class Program { static void Main() {} }\n".to_string(),
                }],
            );
            assert!(
                started.elapsed() < Duration::from_millis(100),
                "paused Hot Reload waited for IO: {:?}",
                started.elapsed()
            );
            assert_eq!(result.outcome, HotReloadApplyOutcome::Rejected);
            assert!(!result.applied);
            assert!(result.requires_rebuild_and_restart);
            assert!(result
                .error_message
                .as_deref()
                .is_some_and(|message| message.contains("supportsMinkHotReload")));
        }
        wait_until(Duration::from_secs(2), || {
            events.lock().unwrap().len() >= 3
        });
        let timeline = lock(&state.timeline_store).query(
            session_id,
            Some(&[DiagnosticEventCategory::HotReload]),
            None,
            None,
        );
        assert_eq!(timeline.events.len(), 3);
        assert!(timeline
            .events
            .iter()
            .all(|event| event.title == "Hot Reload requires rebuild"));
        unsubscribe(subscription);
        drop(state);
    }

    struct TestWebHost {
        statuses: Mutex<VecDeque<crate::debug::web_launch::DevCertStatus>>,
        default_status: crate::debug::web_launch::DevCertStatus,
        opened: Mutex<Vec<String>>,
        checks: std::sync::atomic::AtomicUsize,
    }

    impl TestWebHost {
        fn new(default_status: crate::debug::web_launch::DevCertStatus) -> Arc<Self> {
            Arc::new(Self {
                statuses: Mutex::new(VecDeque::new()),
                default_status,
                opened: Mutex::new(Vec::new()),
                checks: std::sync::atomic::AtomicUsize::new(0),
            })
        }

        fn opened_urls(&self) -> Vec<String> {
            self.opened.lock().unwrap().clone()
        }

        fn checks(&self) -> usize {
            self.checks.load(std::sync::atomic::Ordering::SeqCst)
        }
    }

    impl crate::debug::web_launch::WebLaunchHost for TestWebHost {
        fn open_browser(&self, url: &str) -> Result<(), String> {
            self.opened.lock().unwrap().push(url.to_string());
            Ok(())
        }

        fn check_https_cert(&self, _workspace: &Path) -> crate::debug::web_launch::DevCertStatus {
            self.checks.fetch_add(1, std::sync::atomic::Ordering::SeqCst);
            self.statuses
                .lock()
                .unwrap()
                .pop_front()
                .unwrap_or(self.default_status)
        }
    }

    fn web_launch_request(
        workspace: &Path,
        application_url: Option<&str>,
        launch_browser: bool,
        launch_url: Option<&str>,
    ) -> DebugLaunchRequest {
        let mut request = launch_request(workspace);
        request.application_url = application_url.map(str::to_string);
        request.launch_browser = launch_browser;
        request.launch_url = launch_url.map(str::to_string);
        request
    }

    fn start_web_state(
        server: &MockDapServer,
        client: DapClient,
        host: Arc<TestWebHost>,
        application_url: Option<&str>,
        launch_browser: bool,
        launch_url: Option<&str>,
    ) -> (DebugState, u64) {
        let nanos = SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .map(|duration| duration.as_nanos())
            .unwrap_or(0);
        let root = std::env::temp_dir().join(format!(
            "mink-web-launch-test-{}-{nanos}",
            std::process::id()
        ));
        let workspace = root.join("workspace");
        let storage = root.join("storage");
        fs::create_dir_all(&workspace).unwrap();
        let source = workspace.join("Program.cs");
        fs::write(&source, "class Program {}\n").unwrap();
        server.model.lock().unwrap().source_file = source.to_string_lossy().into_owned();
        let state = DebugState::new_with_web_host(
            workspace.to_string_lossy().into_owned(),
            storage,
            host,
        );
        let queue = Mutex::new(vec![client]);
        state.sessions.set_launch_launcher(move |_request, _cwd| {
            queue
                .lock()
                .unwrap()
                .pop()
                .ok_or_else(|| "mock client unavailable".to_string())
        });
        let request = web_launch_request(
            &workspace,
            application_url,
            launch_browser,
            launch_url,
        );
        let result = state.launch(request);
        assert!(result.started, "launch failed: {}", result.message);
        let session_id = result.session_id.expect("session id");
        let session = state.sessions.get_session(session_id).unwrap();
        assert!(
            session
                .wait_for_snapshot(
                    |snapshot| snapshot.stage == DebugSessionStage::Running,
                    Duration::from_secs(3)
                )
                .is_some(),
            "session did not reach Running"
        );
        (state, session_id)
    }

    #[test]
    fn web_launch_readiness_event_opens_once_and_ignores_disabled_and_stopped_sessions() {
        let _guard = test_lock();
        // HTTP readiness across output chunks opens the resolved relative URL once.
        let (server, client) = MockDapServer::spawn("");
        let host = TestWebHost::new(crate::debug::web_launch::DevCertStatus::Trusted);
        let events = Arc::new(Mutex::new(Vec::new()));
        let capture = Arc::clone(&events);
        let subscription = subscribe(move |event| {
            if let Event::DebugWebLaunchUpdated(snapshot) = event {
                capture.lock().unwrap().push(snapshot.clone());
            }
        });
        let (state, session_id) = start_web_state(
            &server,
            client,
            Arc::clone(&host),
            Some("http://localhost:5080"),
            true,
            Some("swagger"),
        );
        assert_eq!(
            state.web_launch_snapshot(session_id).unwrap().phase,
            DebugWebLaunchPhase::Waiting
        );
        server.emit_output("stdout", "Now lis");
        server.emit_output("stdout", "tening on: http://localhost:5080\n");
        wait_until(Duration::from_secs(3), || {
            state
                .web_launch_snapshot(session_id)
                .is_some_and(|snapshot| snapshot.phase == DebugWebLaunchPhase::Opened)
        });
        assert_eq!(host.opened_urls(), vec!["http://localhost:5080/swagger"]);
        server.emit_output("stdout", "Now listening on: http://localhost:5080\n");
        thread::sleep(Duration::from_millis(40));
        assert_eq!(host.opened_urls().len(), 1);
        assert_eq!(host.checks(), 0);
        assert!(events.lock().unwrap().iter().any(|snapshot| {
            snapshot.session_id == session_id && snapshot.phase == DebugWebLaunchPhase::Opened
        }));
        unsubscribe(subscription);

        // launchBrowser:false reports Disabled and never opens/checks.
        let (server_disabled, client_disabled) = MockDapServer::spawn("");
        let disabled_host = TestWebHost::new(crate::debug::web_launch::DevCertStatus::Trusted);
        let (disabled_state, disabled_id) = start_web_state(
            &server_disabled,
            client_disabled,
            Arc::clone(&disabled_host),
            Some("http://localhost:5080"),
            false,
            None,
        );
        assert_eq!(
            disabled_state.web_launch_snapshot(disabled_id).unwrap().phase,
            DebugWebLaunchPhase::Disabled
        );
        server_disabled.emit_output("stdout", "Now listening on: http://localhost:5080\n");
        thread::sleep(Duration::from_millis(40));
        assert!(disabled_host.opened_urls().is_empty());
        assert_eq!(disabled_host.checks(), 0);

        // Stop before readiness transitions to Failed and ignores late output.
        let (server_stopped, client_stopped) = MockDapServer::spawn("");
        let stopped_host = TestWebHost::new(crate::debug::web_launch::DevCertStatus::Trusted);
        let (stopped_state, stopped_id) = start_web_state(
            &server_stopped,
            client_stopped,
            Arc::clone(&stopped_host),
            Some("http://localhost:5080"),
            true,
            None,
        );
        stopped_state.stop(stopped_id);
        wait_until(Duration::from_secs(3), || {
            stopped_state
                .web_launch_snapshot(stopped_id)
                .is_some_and(|snapshot| snapshot.phase == DebugWebLaunchPhase::Failed)
        });
        let stopped_snapshot = stopped_state.web_launch_snapshot(stopped_id).unwrap();
        assert!(stopped_snapshot.message.contains("ended before"));
        server_stopped.emit_output("stdout", "Now listening on: http://localhost:5080\n");
        thread::sleep(Duration::from_millis(40));
        assert!(stopped_host.opened_urls().is_empty());
    }

    #[test]
    fn web_launch_https_untrusted_and_missing_cert_surfaces_recovery_and_rechecks() {
        let _guard = test_lock();
        let (server, client) = MockDapServer::spawn("");
        let host = TestWebHost::new(crate::debug::web_launch::DevCertStatus::Untrusted);
        let (state, session_id) = start_web_state(
            &server,
            client,
            Arc::clone(&host),
            Some("https://localhost:7080;http://localhost:5080"),
            true,
            Some("/status"),
        );
        server.emit_output(
            "stdout",
            "Now listening on: http://localhost:5080\nNow listening on: https://localhost:7080\n",
        );
        wait_until(Duration::from_secs(3), || {
            state
                .web_launch_snapshot(session_id)
                .is_some_and(|snapshot| {
                    snapshot.phase == DebugWebLaunchPhase::UntrustedCertificate
                        && snapshot.url.as_deref() == Some("https://localhost:7080/status")
                })
        });
        let untrusted = state.web_launch_snapshot(session_id).unwrap();
        assert_eq!(
            untrusted.recovery_command.as_deref(),
            Some(crate::debug::web_launch::HTTPS_TRUST_RECOVERY_COMMAND)
        );
        assert!(host.opened_urls().is_empty());

        host.statuses.lock().unwrap().push_back(crate::debug::web_launch::DevCertStatus::Missing);
        state.recheck_web_launch_certificate(session_id);
        wait_until(Duration::from_secs(3), || {
            state
                .web_launch_snapshot(session_id)
                .is_some_and(|snapshot| snapshot.phase == DebugWebLaunchPhase::MissingCertificate)
        });
        assert!(host.opened_urls().is_empty());
        host.statuses
            .lock()
            .unwrap()
            .push_back(crate::debug::web_launch::DevCertStatus::Trusted);
        state.recheck_web_launch_certificate(session_id);
        wait_until(Duration::from_secs(3), || {
            state
                .web_launch_snapshot(session_id)
                .is_some_and(|snapshot| snapshot.phase == DebugWebLaunchPhase::Opened)
        });
        assert_eq!(host.opened_urls(), vec!["https://localhost:7080/status"]);
        assert_eq!(host.checks(), 3);
    }

    #[test]
    fn raw_exception_info_reads_all_adapter_inner_exception_list_items() {
        let info = DapExceptionInfo {
            exception_id: "System.AggregateException".to_string(),
            description: Some("aggregate".to_string()),
            break_mode: Some("always".to_string()),
            details: json!({
                "innerException": [
                    {
                        "typeName": "System.Exception",
                        "message": "one",
                        "innerException": {
                            "typeName": "System.ArgumentException",
                            "message": "nested"
                        }
                    },
                    {"typeName": "System.Exception", "message": "two"},
                    {"typeName": "System.Exception", "message": "three"}
                ]
            }),
        };
        let raw = raw_exception_info(info);
        assert_eq!(raw.inner_exceptions.len(), 3);
        assert_eq!(raw.inner_exceptions[0].message.as_deref(), Some("one"));
        assert_eq!(raw.inner_exceptions[0].inner_exceptions.len(), 1);
        assert_eq!(
            raw.inner_exceptions[0].inner_exceptions[0]
                .message
                .as_deref(),
            Some("nested")
        );
        assert_eq!(raw.inner_exceptions[1].message.as_deref(), Some("two"));
        assert_eq!(raw.inner_exceptions[2].message.as_deref(), Some("three"));
    }

}
