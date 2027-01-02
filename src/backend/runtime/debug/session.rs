//! Multi-session debug lifecycle, launch/attach orchestration, execution
//! gating, and transient run-to-cursor support (#116, #117, #122, #126,
//! #821, #822).

use std::collections::{BTreeMap, BTreeSet};
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};
use std::sync::{Arc, Condvar, Mutex, MutexGuard, OnceLock, Weak};
use std::thread;
use std::time::{Duration, Instant};

use serde_json::{Map, Value, json};

use crate::debug::app_input::{
    AppInput, ApplicationInputResult, ApplicationInputState, ApplicationInputStatus,
};
use crate::debug::breakpoints::{
    BreakpointStore, BreakpointToggleResult, ExceptionSettingsStore, canonicalize_or_normalize,
    hit_count_matches,
};
use crate::debug::dap::{
    DapBreakpointEvent, DapCapabilities, DapClient, DapError, DapEvent, DapExitedEvent,
    DapFunctionBreakpoint, DapProcessEvent, DapStoppedEvent, DapThreadEvent,
};
use crate::debug::model::{
    BreakpointBinding, BreakpointKind, BreakpointRecord, DebugAttachRequest, DebugLaunchRequest,
    DebugSessionOwnership, DebugSessionSnapshot, DebugSessionStage,
    DebugSessionStage::*, DebugStartResult, DebugStopReason, ExceptionRule, FunctionBreakpointSpec,
    SourceBreakpointSpec,
};
use crate::debug::processes;
use crate::debug::resolver;

const STARTUP_TIMEOUT: Duration = Duration::from_secs(15);
const CAPABILITIES_TIMEOUT: Duration = Duration::from_secs(10);

/// Session IDs are matched across the process-wide event bus, so they must be
/// unique across every WorkspaceTools/DebugSessionManager instance (#1042).
static NEXT_SESSION_ID: AtomicU64 = AtomicU64::new(1);

type LaunchLauncher =
    Arc<dyn Fn(&DebugLaunchRequest, Option<&Path>) -> Result<DapClient, String> + Send + Sync>;
type AttachLauncher =
    Arc<dyn Fn(&DebugAttachRequest, Option<&Path>) -> Result<DapClient, String> + Send + Sync>;
type LaunchPreparer = Arc<dyn Fn(&DebugLaunchRequest, u64) -> bool + Send + Sync>;
type LaunchObserver = Arc<dyn Fn(&DebugLaunchRequest, u64) + Send + Sync>;

/// Lifecycle notifications emitted by a session for runtime side effects.
pub type SessionLifecycleCallback =
    Arc<dyn Fn(&Arc<DebugSession>, SessionLifecycleEvent) + Send + Sync>;

#[derive(Debug, Clone)]
pub enum SessionLifecycleEvent {
    /// The session was just added, before any adapter request (#849).
    Registered,
    Running,
    Stopped,
    Continued,
    Output(crate::debug::dap::DapOutputEvent),
    Module(crate::debug::dap::DapModuleEvent),
    Process(crate::debug::dap::DapProcessEvent),
    Exited,
    Terminated,
    Closed,
}

impl SessionLifecycleEvent {
    fn from_dap(event: &DapEvent) -> Option<Self> {
        match event {
            DapEvent::Stopped(_) => Some(Self::Stopped),
            DapEvent::Continued(_) => Some(Self::Continued),
            DapEvent::Output(output) => Some(Self::Output(output.clone())),
            DapEvent::Module(module) => Some(Self::Module(module.clone())),
            DapEvent::Process(process) => Some(Self::Process(process.clone())),
            DapEvent::Exited(_) => Some(Self::Exited),
            DapEvent::Terminated => Some(Self::Terminated),
            DapEvent::Closed { .. } => Some(Self::Closed),
            _ => None,
        }
    }
}

fn lock<T>(mutex: &Mutex<T>) -> MutexGuard<'_, T> {
    mutex
        .lock()
        .unwrap_or_else(|poisoned| poisoned.into_inner())
}

// ---------------------------------------------------------------------------
// Session state
// ---------------------------------------------------------------------------

#[derive(Debug, Clone, Copy)]
struct RunToFrameTarget {
    thread_id: i64,
    /// Number of frames at or below the target frame when stepping out began.
    target_stack_len: usize,
}

struct SessionState {
    stage: DebugSessionStage,
    stop_generation: u64,
    stop_reason: Option<DebugStopReason>,
    active_thread_id: Option<i64>,
    active_frame_id: Option<i64>,
    current_file: Option<String>,
    current_line: Option<u32>,
    current_column: Option<u32>,
    in_flight_command: Option<String>,
    /// Identifies the latest command so a late response cannot clear or roll
    /// back anything newer.
    command_token: u64,
    active_step: Option<String>,
    /// Active Run to Cursor on a caller frame (#1055).
    run_to_frame: Option<RunToFrameTarget>,
    /// A requested pause has not produced a stop yet.
    pause_pending: bool,
    capabilities: DapCapabilities,
    capabilities_ready: bool,
    has_unseen_background_stop: bool,
    last_resumed_at: Option<Instant>,
    last_elapsed_ms: Option<u64>,
    error_message: Option<String>,
    summary_message: String,
    process_name: String,
    pid: Option<u32>,
    hot_reload_supported: bool,
    initialized_started: bool,
    initialized_received: bool,
    init_sync_completed: bool,
    launch_completed: bool,
    configuration_done_sending: bool,
    configuration_done_completed: bool,
    stop_requested: bool,
    synced_paths: BTreeSet<String>,
    exit_code: Option<i32>,
    last_background_stop_generation: u64,
}

pub struct DebugSession {
    session_id: u64,
    /// Wall-clock Unix ms when this debug session was created; shared timeline origin.
    origin_ms: u64,
    workspace_path: String,
    project_name: String,
    ownership: DebugSessionOwnership,
    client: Arc<DapClient>,
    launch_request: Option<DebugLaunchRequest>,
    attach_request: Option<DebugAttachRequest>,
    /// Present from launch until the session ends; never carried over a restart.
    input: Mutex<Option<AppInput>>,
    active_session_id: Arc<AtomicU64>,
    breakpoints: Arc<Mutex<BreakpointStore>>,
    exceptions: Arc<Mutex<ExceptionSettingsStore>>,
    state: Mutex<SessionState>,
    state_cv: Condvar,
    sync_lock: Mutex<()>,
    terminal_claimed: AtomicBool,
    cleanup_started: AtomicBool,
    finished: AtomicBool,
    lifecycle: Mutex<Option<SessionLifecycleCallback>>,
    self_weak: OnceLock<Weak<DebugSession>>,
}

impl DebugSession {
    #[allow(clippy::too_many_arguments)]
    fn new(
        session_id: u64,
        workspace_path: String,
        project_name: String,
        process_name: String,
        pid: Option<u32>,
        ownership: DebugSessionOwnership,
        client: Arc<DapClient>,
        launch_request: Option<DebugLaunchRequest>,
        attach_request: Option<DebugAttachRequest>,
        hot_reload_supported: bool,
        initial_summary: String,
        active_session_id: Arc<AtomicU64>,
        breakpoints: Arc<Mutex<BreakpointStore>>,
        exceptions: Arc<Mutex<ExceptionSettingsStore>>,
    ) -> Self {
        Self {
            session_id,
            origin_ms: crate::debug::history::now_ms(),
            workspace_path,
            project_name,
            ownership,
            client,
            launch_request,
            attach_request,
            input: Mutex::new(None),
            active_session_id,
            breakpoints,
            exceptions,
            state: Mutex::new(SessionState {
                stage: Starting,
                stop_generation: 0,
                stop_reason: None,
                active_thread_id: None,
                active_frame_id: None,
                current_file: None,
                current_line: None,
                current_column: None,
                in_flight_command: None,
                command_token: 0,
                active_step: None,
                run_to_frame: None,
                pause_pending: false,
                capabilities: DapCapabilities::default(),
                capabilities_ready: false,
                has_unseen_background_stop: false,
                last_resumed_at: None,
                last_elapsed_ms: None,
                error_message: None,
                summary_message: initial_summary,
                process_name,
                pid,
                hot_reload_supported,
                initialized_started: false,
                initialized_received: false,
                init_sync_completed: false,
                launch_completed: false,
                configuration_done_sending: false,
                configuration_done_completed: false,
                stop_requested: false,
                synced_paths: BTreeSet::new(),
                exit_code: None,
                last_background_stop_generation: 0,
            }),
            state_cv: Condvar::new(),
            sync_lock: Mutex::new(()),
            terminal_claimed: AtomicBool::new(false),
            cleanup_started: AtomicBool::new(false),
            finished: AtomicBool::new(false),
            lifecycle: Mutex::new(None),
            self_weak: OnceLock::new(),
        }
    }

    fn bind_self(&self, weak: Weak<DebugSession>) {
        let _ = self.self_weak.set(weak);
    }

    fn set_lifecycle_listener(&self, listener: SessionLifecycleCallback) {
        *lock(&self.lifecycle) = Some(listener);
    }

    fn emit_lifecycle(&self, event: SessionLifecycleEvent) {
        let Some(session) = self.self_weak.get().and_then(Weak::upgrade) else {
            return;
        };
        let listener = lock(&self.lifecycle).clone();
        if let Some(listener) = listener {
            listener(&session, event);
        }
    }

    pub fn session_id(&self) -> u64 {
        self.session_id
    }

    /// Returns `true` once, for the caller that runs end-of-session cleanup.
    pub(crate) fn claim_finished(&self) -> bool {
        !self.finished.swap(true, Ordering::SeqCst)
    }

    /// Shared session timeline origin in Unix milliseconds.
    pub fn origin_ms(&self) -> u64 {
        self.origin_ms
    }

    pub fn workspace_path(&self) -> &str {
        &self.workspace_path
    }

    pub fn project_name(&self) -> &str {
        &self.project_name
    }

    pub fn process_name(&self) -> String {
        lock(&self.state).process_name.clone()
    }

    pub fn pid(&self) -> Option<u32> {
        lock(&self.state).pid
    }

    pub fn ownership(&self) -> DebugSessionOwnership {
        self.ownership
    }

    pub fn stage(&self) -> DebugSessionStage {
        lock(&self.state).stage
    }

    pub fn stop_generation(&self) -> u64 {
        lock(&self.state).stop_generation
    }

    pub fn in_flight_command(&self) -> Option<String> {
        lock(&self.state).in_flight_command.clone()
    }

    pub fn capabilities(&self) -> DapCapabilities {
        lock(&self.state).capabilities.clone()
    }

    /// Adapter capabilities once the initialize response has arrived. Returns
    /// `None` while capabilities are still unknown (#846).
    pub fn known_capabilities(&self) -> Option<DapCapabilities> {
        let state = lock(&self.state);
        state
            .capabilities_ready
            .then(|| state.capabilities.clone())
    }

    pub fn launch_request(&self) -> Option<DebugLaunchRequest> {
        self.launch_request.clone()
    }

    pub fn attach_request(&self) -> Option<DebugAttachRequest> {
        self.attach_request.clone()
    }

    pub fn client(&self) -> Arc<DapClient> {
        self.client.clone()
    }

    pub fn has_unseen_background_stop(&self) -> bool {
        lock(&self.state).has_unseen_background_stop
    }

    pub fn last_elapsed_ms(&self) -> Option<u64> {
        lock(&self.state).last_elapsed_ms
    }

    pub fn terminal_claimed(&self) -> bool {
        self.terminal_claimed.load(Ordering::SeqCst)
    }

    pub fn snapshot(&self) -> DebugSessionSnapshot {
        let state = lock(&self.state);
        self.snapshot_from(&state)
    }

    fn snapshot_from(&self, state: &SessionState) -> DebugSessionSnapshot {
        let elapsed_since_resume_ms = match state.stage {
            Running => state
                .last_resumed_at
                .map(|instant| instant.elapsed().as_millis() as u64)
                .or(state.last_elapsed_ms),
            _ => state.last_elapsed_ms,
        };
        DebugSessionSnapshot {
            workspace_path: self.workspace_path.clone(),
            session_id: self.session_id,
            project_name: self.project_name.clone(),
            process_name: state.process_name.clone(),
            pid: state.pid,
            ownership: self.ownership,
            stage: state.stage,
            stop_generation: state.stop_generation,
            stop_reason: state.stop_reason,
            active_thread_id: state.active_thread_id,
            active_frame_id: state.active_frame_id,
            current_file: state.current_file.clone(),
            current_line: state.current_line,
            current_column: state.current_column,
            elapsed_since_resume_ms,
            in_flight_command: state.in_flight_command.clone(),
            active_step: state.active_step.clone(),
            hot_reload_supported: state.hot_reload_supported,
            function_breakpoints_supported: state.capabilities.supports_function_breakpoints,
            exception_filters_supported: state.capabilities.supports_exception_filter_options
                || !state.capabilities.exception_breakpoint_filters.is_empty(),
            set_variable_supported: state.capabilities.supports_set_variable,
            summary_message: state.summary_message.clone(),
            error_message: state.error_message.clone(),
            has_unseen_background_stop: state.has_unseen_background_stop,
        }
    }

    /// Refreshes the paused top frame and starts a new stop generation after
    /// Hot Reload handlers resumed the process briefly and invalidated adapter
    /// frame/variable references (#837). Does not dispatch the snapshot.
    pub(crate) fn refresh_stop_after_hot_reload(&self) -> Option<DebugSessionSnapshot> {
        let (active_thread_id, stop_generation) = {
            let state = lock(&self.state);
            if state.stage != Paused
                || state.stop_requested
                || state.in_flight_command.is_some()
            {
                return None;
            }
            (state.active_thread_id, state.stop_generation)
        };
        let (thread_id, frame_id, current_file, current_line, current_column, _) =
            fetch_top_frame(self, active_thread_id);
        self.mutate(|state| {
            if state.stage != Paused
                || state.stop_requested
                || state.in_flight_command.is_some()
                || state.stop_generation != stop_generation
            {
                return None;
            }
            state.stop_generation += 1;
            if thread_id.is_some() {
                state.active_thread_id = thread_id;
            }
            state.active_frame_id = frame_id;
            state.current_file = current_file;
            state.current_line = current_line;
            state.current_column = current_column;
            Some(self.snapshot_from(state))
        })
    }

    fn mutate<R>(&self, update: impl FnOnce(&mut SessionState) -> R) -> R {
        let mut guard = lock(&self.state);
        let result = update(&mut guard);
        drop(guard);
        self.state_cv.notify_all();
        result
    }

    fn read<R>(&self, read: impl FnOnce(&SessionState) -> R) -> R {
        let guard = lock(&self.state);
        read(&guard)
    }

    fn emit_current(&self) -> DebugSessionSnapshot {
        let snapshot = self.snapshot();
        crate::events::dispatch(snapshot.clone());
        snapshot
    }

    fn is_terminal(&self) -> bool {
        self.read(|state| matches!(state.stage, Exited | Failed))
    }

    fn is_stopping_or_terminal(&self) -> bool {
        self.terminal_claimed.load(Ordering::SeqCst)
            || self.read(|state| matches!(state.stage, Stopping | Exited | Failed))
    }

    fn ready_for_sync(&self) -> bool {
        self.read(|state| {
            state.initialized_received && !matches!(state.stage, Stopping | Exited | Failed)
        })
    }

    pub fn wait_for_snapshot(
        &self,
        predicate: impl Fn(&DebugSessionSnapshot) -> bool,
        timeout: Duration,
    ) -> Option<DebugSessionSnapshot> {
        let deadline = Instant::now() + timeout;
        let mut guard = lock(&self.state);
        loop {
            let snapshot = self.snapshot_from(&guard);
            if predicate(&snapshot) {
                return Some(snapshot);
            }
            let remaining = deadline.saturating_duration_since(Instant::now());
            if remaining.is_zero() {
                return None;
            }
            let (next, _) = self
                .state_cv
                .wait_timeout(guard, remaining)
                .unwrap_or_else(|poisoned| poisoned.into_inner());
            guard = next;
        }
    }

    pub fn wait_for_stage(
        &self,
        stages: &[DebugSessionStage],
        timeout: Duration,
    ) -> Option<DebugSessionSnapshot> {
        self.wait_for_snapshot(|snapshot| stages.contains(&snapshot.stage), timeout)
    }

    pub fn wait_for_stop_after(
        &self,
        generation: u64,
        timeout: Duration,
    ) -> Option<DebugSessionSnapshot> {
        self.wait_for_snapshot(
            |snapshot| snapshot.stage == Paused && snapshot.stop_generation > generation,
            timeout,
        )
    }

    fn wait_state<R>(
        &self,
        timeout: Duration,
        mut predicate: impl FnMut(&SessionState) -> Option<R>,
    ) -> Option<R> {
        let deadline = Instant::now() + timeout;
        let mut guard = lock(&self.state);
        loop {
            if let Some(result) = predicate(&guard) {
                return Some(result);
            }
            let remaining = deadline.saturating_duration_since(Instant::now());
            if remaining.is_zero() {
                return None;
            }
            let (next, _) = self
                .state_cv
                .wait_timeout(guard, remaining)
                .unwrap_or_else(|poisoned| poisoned.into_inner());
            guard = next;
        }
    }

    fn set_capabilities(&self, capabilities: DapCapabilities) {
        self.mutate(|state| {
            state.capabilities = capabilities;
            state.capabilities_ready = true;
        });
    }

    fn spawn_adapter_cleanup(&self) {
        if self.cleanup_started.swap(true, Ordering::SeqCst) {
            return;
        }
        let client = self.client.clone();
        // Launched sessions own their debuggee process group; attached
        // sessions must only disconnect the adapter and leave the target alive.
        let terminate_debuggee = self.ownership == DebugSessionOwnership::Launched;
        let _ = thread::Builder::new()
            .name("mink-debug-cleanup".to_string())
            .spawn(move || {
                client.shutdown(terminate_debuggee);
            });
    }

    fn clear_transient_only(&self) -> Option<crate::debug::breakpoints::TransientStopRequest> {
        let mut store = lock(&self.breakpoints);
        store.clear_transient_stop(self.session_id)
    }

    pub fn application_input(&self) -> ApplicationInputStatus {
        let input = lock(&self.input);
        self.input_status(input.as_ref())
    }

    /// Writes `line` to the target if it still owns the input the caller saw.
    pub fn send_input(&self, process_generation: u64, line: &str) -> ApplicationInputResult {
        let mut input = lock(&self.input);
        let status = self.input_status(input.as_ref());
        let refuse = |state, message: String| ApplicationInputResult {
            accepted: false,
            state,
            message,
        };
        let Some(input) = input
            .as_mut()
            .filter(|_| status.state == ApplicationInputState::Available)
        else {
            return refuse(status.state, status.message);
        };
        if input.generation() != process_generation {
            return refuse(
                status.state,
                "That line was meant for an earlier run and was not sent.".to_string(),
            );
        }
        match input.send_line(line) {
            Ok(()) => ApplicationInputResult {
                accepted: true,
                state: ApplicationInputState::Available,
                message: "Sent.".to_string(),
            },
            Err(message) if input.is_broken() => refuse(ApplicationInputState::Closed, message),
            Err(message) => refuse(ApplicationInputState::Available, message),
        }
    }

    fn input_status(&self, input: Option<&AppInput>) -> ApplicationInputStatus {
        let (state, message) = if self.ownership == DebugSessionOwnership::Attached {
            (
                ApplicationInputState::Attached,
                "Input is unavailable for a process Mink attached to.",
            )
        } else if self.is_stopping_or_terminal() {
            (
                ApplicationInputState::Exited,
                "The app has exited. Nothing more can be sent.",
            )
        } else {
            match input {
                None => (
                    ApplicationInputState::Unsupported,
                    "This launch has no standard input.",
                ),
                Some(input) if input.is_broken() => (
                    ApplicationInputState::Closed,
                    "Application input is closed.",
                ),
                Some(_) => (ApplicationInputState::Available, "Ready for input."),
            }
        };
        ApplicationInputStatus {
            session_id: self.session_id,
            state,
            process_generation: input.map_or(0, AppInput::generation),
            process_id: self.read(|state| state.pid),
            message: message.to_string(),
        }
    }

    fn finalize_terminal(
        &self,
        stage: DebugSessionStage,
        summary: String,
        error: Option<String>,
        exit_code: Option<i32>,
    ) -> Option<DebugSessionSnapshot> {
        if self
            .terminal_claimed
            .compare_exchange(false, true, Ordering::SeqCst, Ordering::SeqCst)
            .is_err()
        {
            return None;
        }
        // Closing the terminal discards unread input and ends the stream.
        lock(&self.input).take();
        let had_bindings = lock(&self.breakpoints).end_session(self.session_id);
        let active = self.active_session_id.load(Ordering::SeqCst);
        if active == self.session_id {
            self.active_session_id.store(0, Ordering::SeqCst);
        }
        let snapshot = self.mutate(|state| {
            state.stage = stage;
            state.summary_message = summary;
            state.error_message = error;
            state.in_flight_command = None;
            state.active_step = None;
            state.run_to_frame = None;
            state.pause_pending = false;
            state.stop_reason = None;
            state.active_thread_id = None;
            state.active_frame_id = None;
            state.current_file = None;
            state.current_line = None;
            state.current_column = None;
            state.has_unseen_background_stop = false;
            state.configuration_done_sending = false;
            state.exit_code = exit_code;
            state.stop_generation += 1;
            self.snapshot_from(state)
        });
        crate::events::dispatch(snapshot.clone());
        if had_bindings {
            let event = lock(&self.breakpoints).update_event(
                &self.workspace_path,
                Some(self.session_id),
                None,
            );
            crate::events::dispatch(event);
        }
        self.spawn_adapter_cleanup();
        // A failed session may get no adapter event that would end its services.
        if stage == Failed {
            self.emit_lifecycle(SessionLifecycleEvent::Closed);
        }
        Some(snapshot)
    }

    /// Marks the command identified by `token` as accepted by the adapter. A
    /// stop or a newer command may already have replaced it.
    fn on_command_accepted(&self, token: u64) {
        let snapshot = self.mutate(|state| {
            if state.command_token != token {
                return None;
            }
            let command = state.in_flight_command.take()?;
            if command == "continue" && state.stage == Running {
                state.summary_message = "Debugging session is running.".to_string();
            }
            Some(self.snapshot_from(state))
        });
        if let Some(snapshot) = snapshot {
            crate::events::dispatch(snapshot);
        }
    }

    fn pause_pending(&self) -> bool {
        self.read(|state| state.pause_pending)
    }

    fn on_command_error(&self, token: u64, previous_stage: DebugSessionStage, error: &DapError) {
        if self.terminal_claimed.load(Ordering::SeqCst) {
            return;
        }
        if matches!(error, DapError::Closed) {
            self.finalize_terminal(
                Failed,
                "Debug adapter connection closed.".to_string(),
                Some(error.to_string()),
                None,
            );
            return;
        }
        let snapshot = self.mutate(|state| {
            if matches!(state.stage, Stopping | Exited | Failed) || state.command_token != token {
                return None;
            }
            // A stop clears the command, so a rejection that arrives after it
            // must not roll the stage back.
            let command = state.in_flight_command.take()?;
            if command == "pause" {
                state.pause_pending = false;
            } else {
                state.active_step = None;
                if command == "runToFrame" {
                    state.run_to_frame = None;
                }
            }
            state.stage = previous_stage;
            state.error_message = Some(error.to_string());
            state.summary_message = "Execution command failed.".to_string();
            Some(self.snapshot_from(state))
        });
        if let Some(snapshot) = snapshot {
            crate::events::dispatch(snapshot);
        }
    }
}

// ---------------------------------------------------------------------------
// Breakpoint/exception synchronization helpers
// ---------------------------------------------------------------------------

fn sync_source_file(session: &DebugSession, path: &str) -> Option<String> {
    if !session.ready_for_sync() || session.client.is_closed() {
        return None;
    }
    let _sync_guard = lock(&session.sync_lock);
    if !session.ready_for_sync() || session.client.is_closed() {
        return None;
    }
    let payload = {
        let store = lock(&session.breakpoints);
        store.build_source_payload_for_session(session.session_id, path)
    };
    if payload.canonical_path.is_empty() {
        return None;
    }
    session.mutate(|state| {
        state.synced_paths.insert(payload.canonical_path.clone());
    });
    let requests = payload.requests();
    match session
        .client
        .set_breakpoints(&payload.canonical_path, &requests)
    {
        Ok(dap_breakpoints) => {
            let (warning, event) = {
                let mut store = lock(&session.breakpoints);
                store.apply_adapter_source_response(
                    session.session_id,
                    &payload.canonical_path,
                    &dap_breakpoints,
                );
                let warning = store.rejection_message(
                    session.session_id,
                    &store.source_breakpoints_for_path(&payload.canonical_path),
                );
                let event = store.update_event(
                    &session.workspace_path,
                    Some(session.session_id),
                    warning.clone(),
                );
                (warning, event)
            };
            crate::events::dispatch(event);
            warning
        }
        Err(error) => {
            if matches!(error, DapError::Closed) {
                return None;
            }
            let warning = Some(format!(
                "Could not update breakpoints in the debug adapter: {error}"
            ));
            let event = {
                let store = lock(&session.breakpoints);
                store.update_event(
                    &session.workspace_path,
                    Some(session.session_id),
                    warning.clone(),
                )
            };
            crate::events::dispatch(event);
            warning
        }
    }
}

fn sync_function_breakpoints(session: &DebugSession) -> Option<String> {
    if !session.ready_for_sync() || session.client.is_closed() {
        return None;
    }
    let _sync_guard = lock(&session.sync_lock);
    if !session.ready_for_sync() || session.client.is_closed() {
        return None;
    }
    let capabilities = session.capabilities();
    let function_count = lock(&session.breakpoints).function_breakpoints().len();
    if !capabilities.supports_function_breakpoints {
        if function_count == 0 {
            return None;
        }
        let (warning, event) = {
            let mut store = lock(&session.breakpoints);
            store.apply_adapter_function_response(session.session_id, &[], false);
            let warning =
                Some("The active debug adapter does not support function breakpoints.".to_string());
            let event = store.update_event(
                &session.workspace_path,
                Some(session.session_id),
                warning.clone(),
            );
            (warning, event)
        };
        crate::events::dispatch(event);
        return warning;
    }
    let requests: Vec<DapFunctionBreakpoint> = {
        let store = lock(&session.breakpoints);
        store
            .dap_function_payload(session.session_id)
            .into_iter()
            .map(|(_, breakpoint)| breakpoint)
            .collect()
    };
    match session.client.set_function_breakpoints(&requests) {
        Ok(dap_breakpoints) => {
            let (warning, event) = {
                let mut store = lock(&session.breakpoints);
                store.apply_adapter_function_response(session.session_id, &dap_breakpoints, true);
                let warning =
                    store.rejection_message(session.session_id, &store.function_breakpoints());
                let event = store.update_event(
                    &session.workspace_path,
                    Some(session.session_id),
                    warning.clone(),
                );
                (warning, event)
            };
            if !requests.is_empty() || function_count > 0 {
                crate::events::dispatch(event);
            }
            warning
        }
        Err(error) => {
            if matches!(error, DapError::Closed) {
                return None;
            }
            let warning = Some(format!(
                "Could not update function breakpoints in the debug adapter: {error}"
            ));
            if function_count > 0 {
                let event = {
                    let store = lock(&session.breakpoints);
                    store.update_event(
                        &session.workspace_path,
                        Some(session.session_id),
                        warning.clone(),
                    )
                };
                crate::events::dispatch(event);
            }
            warning
        }
    }
}

fn sync_exception_filters(session: &DebugSession) {
    if !session.ready_for_sync() || session.client.is_closed() {
        return;
    }
    let _sync_guard = lock(&session.sync_lock);
    if !session.ready_for_sync() || session.client.is_closed() {
        return;
    }
    let capabilities = session.capabilities();
    let config = {
        let exceptions = lock(&session.exceptions);
        exceptions.build_dap_exception_filters(&capabilities)
    };
    let _ = session.client.set_exception_breakpoints_config(&config);
}

/// Clears a transient run-to-cursor stop and restores the user breakpoints
/// for its file on the active adapter.
fn clear_transient_and_resync(session: &DebugSession) {
    let _sync_guard = lock(&session.sync_lock);
    let cleared = {
        let mut store = lock(&session.breakpoints);
        store.clear_transient_stop(session.session_id)
    };
    let Some(cleared) = cleared else {
        return;
    };
    if session.is_stopping_or_terminal() || session.client.is_closed() {
        return;
    }
    let payload = {
        let store = lock(&session.breakpoints);
        store.build_source_payload_for_session(session.session_id, &cleared.canonical_path)
    };
    session.mutate(|state| {
        state.synced_paths.insert(payload.canonical_path.clone());
    });
    let requests = payload.requests();
    match session
        .client
        .set_breakpoints(&payload.canonical_path, &requests)
    {
        Ok(dap_breakpoints) => {
            let event = {
                let mut store = lock(&session.breakpoints);
                store.apply_adapter_source_response(
                    session.session_id,
                    &payload.canonical_path,
                    &dap_breakpoints,
                );
                store.update_event(&session.workspace_path, Some(session.session_id), None)
            };
            crate::events::dispatch(event);
        }
        Err(_) => {}
    }
}

// ---------------------------------------------------------------------------
// DAP event handlers
// ---------------------------------------------------------------------------

fn handle_dap_event(session: &Arc<DebugSession>, event: DapEvent) {
    match event {
        DapEvent::Initialized => handle_initialized(session),
        DapEvent::Stopped(stopped) => handle_stopped(session, stopped),
        DapEvent::Continued(continued) => handle_continued(session, continued),
        DapEvent::Exited(exited) => handle_exited(session, exited),
        DapEvent::Terminated => handle_terminated(session),
        DapEvent::Breakpoint(breakpoint) => handle_breakpoint_event(session, breakpoint),
        DapEvent::Process(process) => handle_process_event(session, process),
        DapEvent::Thread(thread) => handle_thread_event(session, thread),
        DapEvent::Output(_) | DapEvent::Module(_) | DapEvent::Raw { .. } => {}
        DapEvent::Closed { message } => handle_closed(session, message),
    }
}

fn handle_initialized(session: &Arc<DebugSession>) {
    {
        let mut state = lock(&session.state);
        if state.initialized_started
            || state.stop_requested
            || matches!(state.stage, Stopping | Exited | Failed)
        {
            return;
        }
        state.initialized_started = true;
        drop(state);
        session.state_cv.notify_all();
    }
    // Wait for `initialize` to store the adapter capabilities before syncing.
    let ready = session.wait_state(CAPABILITIES_TIMEOUT, |state| {
        if matches!(state.stage, Stopping | Exited | Failed) {
            Some(false)
        } else if state.capabilities_ready {
            Some(true)
        } else {
            None
        }
    });
    if ready != Some(true) || session.is_stopping_or_terminal() {
        return;
    }
    session.mutate(|state| {
        state.initialized_received = true;
    });

    let source_paths = lock(&session.breakpoints).source_paths();
    for path in source_paths {
        if session.is_stopping_or_terminal() || session.client.is_closed() {
            return;
        }
        sync_source_file(session, &path);
    }
    if session.is_stopping_or_terminal() || session.client.is_closed() {
        return;
    }
    sync_function_breakpoints(session);
    if session.is_stopping_or_terminal() || session.client.is_closed() {
        return;
    }
    sync_exception_filters(session);
    if session.is_stopping_or_terminal() || session.client.is_closed() {
        return;
    }
    session.mutate(|state| {
        state.init_sync_completed = true;
    });
    maybe_send_configuration_done(session);
}

fn maybe_send_configuration_done(session: &DebugSession) {
    let (should_send, supports, snapshot) = {
        let mut state = lock(&session.state);
        if !state.initialized_received
            || !state.init_sync_completed
            || !state.launch_completed
            || state.configuration_done_completed
            || state.configuration_done_sending
            || state.stop_requested
            || matches!(state.stage, Stopping | Exited | Failed)
        {
            return;
        }
        state.configuration_done_sending = true;
        let snapshot = if state.stage == Starting {
            state.stage = Running;
            state.summary_message = "Debugging session is running.".to_string();
            state.last_resumed_at = Some(Instant::now());
            state.last_elapsed_ms = None;
            Some(session.snapshot_from(&state))
        } else {
            None
        };
        (
            true,
            state.capabilities.supports_configuration_done,
            snapshot,
        )
    };
    if let Some(snapshot) = snapshot {
        crate::events::dispatch(snapshot);
        session.emit_lifecycle(SessionLifecycleEvent::Running);
    }
    if !should_send {
        return;
    }
    if !supports {
        session.mutate(|state| {
            state.configuration_done_sending = false;
            state.configuration_done_completed = true;
        });
        return;
    }
    match session.client.configuration_done() {
        Ok(()) => {
            let transitioned = session.mutate(|state| {
                state.configuration_done_sending = false;
                state.configuration_done_completed = true;
                if state.stage == Starting {
                    state.stage = Running;
                    state.summary_message = "Debugging session is running.".to_string();
                    state.last_resumed_at = Some(Instant::now());
                    true
                } else {
                    false
                }
            });
            if transitioned {
                session.emit_lifecycle(SessionLifecycleEvent::Running);
            }
        }
        Err(error) => {
            let stopping = session.read(|state| {
                state.stop_requested || matches!(state.stage, Stopping | Exited | Failed)
            });
            if stopping || session.terminal_claimed.load(Ordering::SeqCst) {
                session.mutate(|state| {
                    state.configuration_done_sending = false;
                });
                return;
            }
            session.mutate(|state| {
                state.configuration_done_sending = false;
            });
            session.finalize_terminal(
                Failed,
                "Could not finish debugger configuration.".to_string(),
                Some(error.to_string()),
                None,
            );
        }
    }
}

fn fetch_top_frame(
    session: &DebugSession,
    thread_id: Option<i64>,
) -> (
    Option<i64>,
    Option<i64>,
    Option<String>,
    Option<u32>,
    Option<u32>,
    Option<String>,
) {
    let thread_id = match thread_id {
        Some(id) => Some(id),
        None => session
            .client
            .threads()
            .ok()
            .and_then(|threads| threads.into_iter().next().map(|thread| thread.id)),
    };
    let Some(thread_id) = thread_id else {
        return (None, None, None, None, None, None);
    };
    let frames = session
        .client
        .stack_trace(thread_id, Some(0), Some(1))
        .unwrap_or_default();
    let Some(frame) = frames.into_iter().next() else {
        return (Some(thread_id), None, None, None, None, None);
    };
    let file = frame
        .source_path
        .as_deref()
        .filter(|path| !path.trim().is_empty())
        .map(canonicalize_or_normalize);
    let line = frame.line.filter(|line| *line > 0);
    let column = frame.column.filter(|column| *column > 0);
    let frame_id = (frame.id >= 0).then_some(frame.id);
    (Some(thread_id), frame_id, file, line, column, Some(frame.name))
}

fn resolve_run_to_frame_target(
    session: &DebugSession,
    frame_id: i64,
) -> Result<RunToFrameTarget, String> {
    let active_thread_id = lock(&session.state).active_thread_id;
    let threads = session
        .client
        .threads()
        .map_err(|error| format!("Could not read debug threads for Run to Cursor: {error}"))?;
    let mut thread_ids = Vec::with_capacity(threads.len() + 1);
    if let Some(thread_id) = active_thread_id {
        thread_ids.push(thread_id);
    }
    for thread in threads {
        if !thread_ids.contains(&thread.id) {
            thread_ids.push(thread.id);
        }
    }
    let mut in_top_frame = false;
    for thread_id in thread_ids {
        let Ok(frames) = session.client.stack_trace(thread_id, Some(0), None) else {
            continue;
        };
        if let Some(index) = frames.iter().position(|frame| frame.id == frame_id) {
            if index == 0 {
                in_top_frame = true;
                continue;
            }
            return Ok(RunToFrameTarget {
                thread_id,
                target_stack_len: frames.len() - index,
            });
        }
    }
    if in_top_frame {
        Err(
            "Run to Cursor on a caller frame requires a frame below the current top frame."
                .to_string(),
        )
    } else {
        Err(format!(
            "Frame {frame_id} was not found in the current call stack."
        ))
    }
}

fn map_stop_reason(reason: &str) -> DebugStopReason {
    match reason.trim().to_ascii_lowercase().as_str() {
        "entry" => DebugStopReason::Entry,
        "breakpoint" => DebugStopReason::Breakpoint,
        "function breakpoint" | "functionbreakpoint" => DebugStopReason::FunctionBreakpoint,
        "step" => DebugStopReason::Step,
        "pause" => DebugStopReason::Pause,
        "exception" => DebugStopReason::Exception,
        "goto" | "runtocursor" | "run-to-cursor" => DebugStopReason::RunToCursor,
        _ => DebugStopReason::Other,
    }
}

enum RunToFrameProgress {
    Inactive,
    Reached,
    Continuing,
    Ended(Option<String>),
    Aborted,
}

/// Drives a pending Run to Cursor on a caller frame (#1055). The target frame's
/// stack height stays fixed while frames above it return, so recursion counts
/// depth instead of method names; external frames skipped by Just My Code do
/// not add extra step-outs.
fn advance_run_to_frame(
    session: &DebugSession,
    stopped: &DapStoppedEvent,
    mapped_reason: DebugStopReason,
) -> RunToFrameProgress {
    let Some(target) = lock(&session.state).run_to_frame else {
        return RunToFrameProgress::Inactive;
    };
    let same_thread = stopped
        .thread_id
        .is_none_or(|thread_id| thread_id == target.thread_id);
    if mapped_reason != DebugStopReason::Step || !same_thread || session.pause_pending() {
        lock(&session.state).run_to_frame = None;
        return RunToFrameProgress::Ended(None);
    }
    if session.is_stopping_or_terminal() {
        return RunToFrameProgress::Aborted;
    }
    let frames = match session.client.stack_trace(target.thread_id, Some(0), None) {
        Ok(frames) => frames,
        Err(error) => {
            lock(&session.state).run_to_frame = None;
            return RunToFrameProgress::Ended(Some(format!(
                "Run to Cursor could not inspect the call stack: {error}"
            )));
        }
    };
    if frames.len() == target.target_stack_len {
        lock(&session.state).run_to_frame = None;
        return RunToFrameProgress::Reached;
    }
    if frames.len() < target.target_stack_len {
        lock(&session.state).run_to_frame = None;
        return RunToFrameProgress::Ended(None);
    }
    if session.is_stopping_or_terminal() {
        return RunToFrameProgress::Aborted;
    }
    let can_step = {
        let state = lock(&session.state);
        state.run_to_frame.is_some()
            && state.stage == Running
            && !state.stop_requested
            && !state.pause_pending
    };
    if !can_step {
        lock(&session.state).run_to_frame = None;
        return RunToFrameProgress::Ended(None);
    }
    match session.client.step_out(target.thread_id) {
        Ok(()) => RunToFrameProgress::Continuing,
        Err(error) => {
            lock(&session.state).run_to_frame = None;
            if matches!(error, DapError::Closed) {
                session.finalize_terminal(
                    Failed,
                    "Debug adapter connection closed.".to_string(),
                    Some(error.to_string()),
                    None,
                );
                return RunToFrameProgress::Aborted;
            }
            RunToFrameProgress::Ended(Some(format!(
                "Run to Cursor could not step out again: {error}"
            )))
        }
    }
}

fn handle_stopped(session: &Arc<DebugSession>, stopped: DapStoppedEvent) {
    if session.is_stopping_or_terminal() || session.terminal_claimed.load(Ordering::SeqCst) {
        return;
    }
    let capabilities = session.capabilities();
    let mapped_reason = map_stop_reason(&stopped.reason);
    let mut run_to_frame_reached = false;
    let mut run_to_frame_error = None;
    match advance_run_to_frame(session, &stopped, mapped_reason) {
        RunToFrameProgress::Inactive | RunToFrameProgress::Ended(None) => {}
        RunToFrameProgress::Ended(error) => run_to_frame_error = error,
        RunToFrameProgress::Reached => run_to_frame_reached = true,
        RunToFrameProgress::Continuing | RunToFrameProgress::Aborted => return,
    }
    let mut top_frame = None;

    // Client-side hit counts stay session-local; only confirmed stops need frame details.
    if !capabilities.supports_hit_conditional_breakpoints
        && mapped_reason == DebugStopReason::Breakpoint
    {
        let identified = {
            let store = lock(&session.breakpoints);
            if stopped.hit_breakpoint_ids.is_empty()
                || store
                    .transient_stop_for_session(session.session_id)
                    .is_some()
            {
                None
            } else {
                stopped
                    .hit_breakpoint_ids
                    .iter()
                    .map(|id| store.breakpoint_for_adapter_id(session.session_id, *id))
                    .collect::<Option<Vec<_>>>()
            }
        };
        let matching = identified.unwrap_or_else(|| {
            let frame = fetch_top_frame(session, stopped.thread_id);
            let matching = {
                let store = lock(&session.breakpoints);
                match (frame.2.as_deref(), frame.3) {
                    (Some(file), Some(line)) => store
                        .source_breakpoints_for_path(file)
                        .into_iter()
                        .filter(|record| {
                            record.requested_line == Some(line)
                                || store
                                    .binding(session.session_id, &record.id)
                                    .is_some_and(|binding| binding.bound_line == Some(line))
                        })
                        .collect(),
                    _ => Vec::new(),
                }
            };
            top_frame = Some(frame);
            matching
        });
        let mut should_stop = !matching.iter().any(|record| record.enabled);
        let mut exhausted_paths = BTreeSet::new();
        {
            let mut store = lock(&session.breakpoints);
            for record in matching.iter().filter(|record| record.enabled) {
                if record.kind != BreakpointKind::Source {
                    should_stop = true;
                    continue;
                }
                if let (Some(operator), Some(value)) =
                    (record.hit_count_operator, record.hit_count_value)
                {
                    let count = store.record_client_hit(session.session_id, &record.id);
                    should_stop |= hit_count_matches(operator, value, count);
                    if operator == crate::debug::model::HitCountOperator::Equal
                        && count == value
                        && let Some(path) = &record.canonical_path
                    {
                        exhausted_paths.insert(path.clone());
                    }
                } else {
                    should_stop = true;
                }
            }
            if let Some(transient) = store.transient_stop_for_session(session.session_id)
                && let Some(frame) = &top_frame
                && frame.2.as_deref() == Some(transient.canonical_path.as_str())
                && frame.3 == Some(transient.line)
            {
                should_stop = true;
            }
        }
        for path in exhausted_paths {
            sync_source_file(session, &path);
        }
        if !should_stop && !session.pause_pending() {
            let thread_id = top_frame
                .as_ref()
                .and_then(|frame| frame.0)
                .or(stopped.thread_id);
            if let Ok(thread_id) = resolve_thread_id(session, thread_id) {
                let _ = session.client.continue_execution(thread_id);
                return;
            }
        }
    }
    let (thread_id, frame_id, current_file, current_line, current_column, frame_name) =
        top_frame.unwrap_or_else(|| fetch_top_frame(session, stopped.thread_id));

    // Skip stops caused by a rejected conditional breakpoint so invalid
    // conditions never silently behave as unconditional breakpoints.
    if mapped_reason == DebugStopReason::Breakpoint
        && let Some(file) = current_file.as_deref()
        && let Some(line) = current_line
    {
        let skip_rejected = {
            let store = lock(&session.breakpoints);
            let records = store.source_breakpoints_for_path(file);
            let matching: Vec<&BreakpointRecord> = records
                .iter()
                .filter(|record| {
                    record.enabled
                        && (record.requested_line == Some(line)
                            || store
                                .binding(session.session_id, &record.id)
                                .is_some_and(|binding| binding.bound_line == Some(line)))
                })
                .collect();
            let has_valid = matching
                .iter()
                .any(|record| !store.is_rejected(session.session_id, record));
            !has_valid
                && matching.iter().any(|record| {
                    store.is_rejected(session.session_id, record)
                        && (record.condition.is_some() || record.hit_count_value.is_some())
                })
        };
        if skip_rejected && !session.pause_pending() {
            if let Some(thread_id) = thread_id {
                let _ = session.client.continue_execution(thread_id);
            }
            return;
        }
    }

    let transient = {
        let store = lock(&session.breakpoints);
        store.transient_stop_for_session(session.session_id)
    };
    let transient_matches = transient.as_ref().is_some_and(|request| {
        current_line == Some(request.line)
            && current_file.as_deref() == Some(request.canonical_path.as_str())
    });
    let mut reason = mapped_reason;
    if run_to_frame_reached
        || (transient_matches
            && matches!(reason, DebugStopReason::Breakpoint | DebugStopReason::Other))
    {
        reason = DebugStopReason::RunToCursor;
    }
    // Any confirmed stop cleans up an active transient request.
    if transient.is_some() {
        clear_transient_and_resync(session);
    }
    if session.is_stopping_or_terminal() {
        return;
    }

    if matches!(
        mapped_reason,
        DebugStopReason::Breakpoint | DebugStopReason::FunctionBreakpoint
    ) && let (Some(name), Some(path), Some(line)) =
        (frame_name.as_deref(), current_file.as_deref(), current_line)
    {
        let update = {
            let mut store = lock(&session.breakpoints);
            store
                .record_function_stop_location(
                    session.session_id,
                    &stopped.hit_breakpoint_ids,
                    name,
                    path,
                    line,
                )
                .then(|| {
                    let warning =
                        store.rejection_message(session.session_id, &store.function_breakpoints());
                    store.update_event(&session.workspace_path, Some(session.session_id), warning)
                })
        };
        if let Some(update) = update {
            crate::events::dispatch(update);
        }
    }

    let active_id = session.active_session_id.load(Ordering::SeqCst);
    let marks_background = matches!(
        reason,
        DebugStopReason::Breakpoint
            | DebugStopReason::FunctionBreakpoint
            | DebugStopReason::Exception
            | DebugStopReason::RunToCursor
    );
    let is_background = active_id != 0 && active_id != session.session_id;
    let summary = match reason {
        DebugStopReason::Entry => "Paused at entry point.".to_string(),
        DebugStopReason::Breakpoint => match (current_file.as_deref(), current_line) {
            (Some(file), Some(line)) => format!(
                "Paused on breakpoint at {}:{line}.",
                Path::new(file)
                    .file_name()
                    .map(|name| name.to_string_lossy().into_owned())
                    .unwrap_or_else(|| file.to_string())
            ),
            _ => "Paused on breakpoint.".to_string(),
        },
        DebugStopReason::FunctionBreakpoint => "Paused on function breakpoint.".to_string(),
        DebugStopReason::Step => "Paused after step.".to_string(),
        DebugStopReason::Pause => "Paused.".to_string(),
        DebugStopReason::Exception => {
            let detail = stopped
                .text
                .clone()
                .or(stopped.description.clone())
                .unwrap_or_else(|| "Paused on exception.".to_string());
            format!("Paused on exception: {detail}")
        }
        DebugStopReason::RunToCursor => "Paused at run-to-cursor location.".to_string(),
        DebugStopReason::Other => "Paused.".to_string(),
    };

    let snapshot = session.mutate(|state| {
        if state.stop_requested || matches!(state.stage, Stopping | Exited | Failed) {
            return None;
        }
        let elapsed = state
            .last_resumed_at
            .map(|instant| instant.elapsed().as_millis() as u64);
        if elapsed.is_some() {
            state.last_elapsed_ms = elapsed;
        }
        state.stop_generation += 1;
        state.stage = Paused;
        state.stop_reason = Some(reason);
        state.active_thread_id = thread_id;
        state.active_frame_id = frame_id;
        state.current_file = current_file;
        state.current_line = current_line;
        state.current_column = current_column;
        state.in_flight_command = None;
        state.active_step = None;
        state.run_to_frame = None;
        state.pause_pending = false;
        state.error_message = run_to_frame_error;
        state.summary_message = summary;
        if is_background && marks_background {
            state.has_unseen_background_stop = true;
            state.last_background_stop_generation = state.stop_generation;
        }
        Some(session.snapshot_from(state))
    });
    if let Some(snapshot) = snapshot {
        crate::events::dispatch(snapshot);
    }
}

fn handle_continued(session: &Arc<DebugSession>, continued: crate::debug::dap::DapContinuedEvent) {
    if session.is_stopping_or_terminal() || session.terminal_claimed.load(Ordering::SeqCst) {
        return;
    }
    let snapshot = session.mutate(|state| {
        if state.stage != Paused {
            return None;
        }
        state.stop_generation += 1;
        state.stage = Running;
        state.stop_reason = None;
        state.active_frame_id = None;
        state.current_file = None;
        state.current_line = None;
        state.current_column = None;
        state.last_resumed_at = Some(Instant::now());
        state.last_elapsed_ms = None;
        if let Some(thread_id) = continued.thread_id {
            state.active_thread_id = Some(thread_id);
        }
        if state.in_flight_command.is_none() && state.active_step.is_none() {
            state.summary_message = "Debugging session is running.".to_string();
        }
        Some(session.snapshot_from(state))
    });
    if let Some(snapshot) = snapshot {
        crate::events::dispatch(snapshot);
    }
}

fn handle_exited(session: &Arc<DebugSession>, exited: DapExitedEvent) {
    if session.terminal_claimed.load(Ordering::SeqCst) {
        return;
    }
    let summary = match exited.exit_code {
        Some(code) => format!("Debuggee exited with code {code}."),
        None => "Debuggee exited.".to_string(),
    };
    session.finalize_terminal(Exited, summary, None, exited.exit_code);
}

fn handle_terminated(session: &Arc<DebugSession>) {
    if session.terminal_claimed.load(Ordering::SeqCst) {
        return;
    }
    let stopping = session.read(|state| state.stop_requested);
    let summary = if stopping {
        "Debugging session stopped.".to_string()
    } else {
        "Debugging session terminated.".to_string()
    };
    session.finalize_terminal(Exited, summary, None, None);
}

fn handle_closed(session: &Arc<DebugSession>, message: Option<String>) {
    if session.terminal_claimed.load(Ordering::SeqCst) {
        return;
    }
    let stopping = session.read(|state| state.stop_requested || matches!(state.stage, Stopping));
    if stopping {
        session.finalize_terminal(Exited, "Debugging session stopped.".to_string(), None, None);
    } else {
        let detail = message
            .filter(|message| !message.trim().is_empty())
            .unwrap_or_else(|| "Debug adapter connection closed unexpectedly.".to_string());
        session.finalize_terminal(
            Failed,
            "The debug adapter exited unexpectedly.".to_string(),
            Some(detail),
            None,
        );
    }
}

fn handle_breakpoint_event(session: &Arc<DebugSession>, event: DapBreakpointEvent) {
    let Some(breakpoint) = event.breakpoint else {
        return;
    };
    if session.is_stopping_or_terminal() {
        return;
    }
    let event = {
        let mut store = lock(&session.breakpoints);
        if store
            .apply_adapter_breakpoint_event(session.session_id, &breakpoint)
            .is_none()
        {
            return;
        }
        let warning = store.rejection_message(session.session_id, &store.breakpoints());
        store.update_event(&session.workspace_path, Some(session.session_id), warning)
    };
    crate::events::dispatch(event);
}

fn handle_process_event(session: &Arc<DebugSession>, event: DapProcessEvent) {
    if session.terminal_claimed.load(Ordering::SeqCst) {
        return;
    }
    let changed = session.mutate(|state| {
        let mut changed = false;
        if let Some(pid) = event.pid
            && state.pid != Some(pid)
        {
            state.pid = Some(pid);
            changed = true;
        }
        if state.process_name.trim().is_empty() && !event.name.trim().is_empty() {
            state.process_name = event.name.clone();
            changed = true;
        }
        if changed {
            Some(session.snapshot_from(state))
        } else {
            None
        }
    });
    if let Some(snapshot) = changed {
        crate::events::dispatch(snapshot);
    }
}

fn handle_thread_event(session: &Arc<DebugSession>, event: DapThreadEvent) {
    if session.terminal_claimed.load(Ordering::SeqCst) {
        return;
    }
    if event.reason == "exited"
        && let Some(thread_id) = event.thread_id
    {
        let snapshot = session.mutate(|state| {
            if state.active_thread_id == Some(thread_id) {
                state.active_thread_id = None;
                return Some(session.snapshot_from(state));
            }
            None
        });
        if let Some(snapshot) = snapshot {
            crate::events::dispatch(snapshot);
        }
    }
}

// ---------------------------------------------------------------------------
// Session manager
// ---------------------------------------------------------------------------

struct ManagerState {
    sessions: BTreeMap<u64, Arc<DebugSession>>,
}

pub struct DebugSessionManager {
    workspace_path: String,
    storage_dir: PathBuf,
    breakpoints: Arc<Mutex<BreakpointStore>>,
    exceptions: Arc<Mutex<ExceptionSettingsStore>>,
    state: Arc<Mutex<ManagerState>>,
    active_session_id: Arc<AtomicU64>,
    launch_launcher: Mutex<Option<LaunchLauncher>>,
    attach_launcher: Mutex<Option<AttachLauncher>>,
    launch_preparer: Mutex<Option<LaunchPreparer>>,
    launch_observer: Mutex<Option<LaunchObserver>>,
    lifecycle: Mutex<Option<SessionLifecycleCallback>>,
}

impl DebugSessionManager {
    pub fn new(workspace_path: impl Into<String>, storage_dir: impl AsRef<Path>) -> Self {
        let workspace_path = workspace_path.into();
        let storage_dir = storage_dir.as_ref().to_path_buf();
        Self {
            workspace_path,
            breakpoints: Arc::new(Mutex::new(BreakpointStore::new(&storage_dir))),
            exceptions: Arc::new(Mutex::new(ExceptionSettingsStore::new(&storage_dir))),
            storage_dir,
            state: Arc::new(Mutex::new(ManagerState {
                sessions: BTreeMap::new(),
            })),
            active_session_id: Arc::new(AtomicU64::new(0)),
            launch_launcher: Mutex::new(None),
            attach_launcher: Mutex::new(None),
            launch_preparer: Mutex::new(None),
            launch_observer: Mutex::new(None),
            lifecycle: Mutex::new(None),
        }
    }

    pub fn workspace_path(&self) -> &str {
        &self.workspace_path
    }

    pub fn storage_dir(&self) -> &Path {
        &self.storage_dir
    }

    pub fn breakpoint_store(&self) -> Arc<Mutex<BreakpointStore>> {
        self.breakpoints.clone()
    }

    pub fn exception_settings(&self) -> Arc<Mutex<ExceptionSettingsStore>> {
        self.exceptions.clone()
    }

    pub fn set_launch_launcher(
        &self,
        launcher: impl Fn(&DebugLaunchRequest, Option<&Path>) -> Result<DapClient, String>
        + Send
        + Sync
        + 'static,
    ) {
        *lock(&self.launch_launcher) = Some(Arc::new(launcher));
    }

    pub fn set_attach_launcher(
        &self,
        launcher: impl Fn(&DebugAttachRequest, Option<&Path>) -> Result<DapClient, String>
        + Send
        + Sync
        + 'static,
    ) {
        *lock(&self.attach_launcher) = Some(Arc::new(launcher));
    }

    /// Registers a pre-launch hook that prepares per-session state (for example
    /// Hot Reload baseline modules) after the session id is allocated.
    pub fn set_launch_preparer(
        &self,
        preparer: impl Fn(&DebugLaunchRequest, u64) -> bool + Send + Sync + 'static,
    ) {
        *lock(&self.launch_preparer) = Some(Arc::new(preparer));
    }

    pub fn set_launch_observer(
        &self,
        observer: impl Fn(&DebugLaunchRequest, u64) + Send + Sync + 'static,
    ) {
        *lock(&self.launch_observer) = Some(Arc::new(observer));
    }

    pub fn set_lifecycle_listener(
        &self,
        listener: impl Fn(&Arc<DebugSession>, SessionLifecycleEvent) + Send + Sync + 'static,
    ) {
        *lock(&self.lifecycle) = Some(Arc::new(listener));
    }

    fn allocate_session_id(&self) -> u64 {
        NEXT_SESSION_ID.fetch_add(1, Ordering::Relaxed)
    }

    fn sessions_snapshot(&self) -> Vec<Arc<DebugSession>> {
        lock(&self.state).sessions.values().cloned().collect()
    }

    fn insert_session(&self, session: Arc<DebugSession>) {
        let lifecycle = lock(&self.lifecycle).clone();
        if let Some(listener) = &lifecycle {
            session.set_lifecycle_listener(Arc::clone(listener));
            listener(&session, SessionLifecycleEvent::Registered);
        }
        let weak = Arc::downgrade(&session);
        session.bind_self(weak.clone());
        let state = Arc::clone(&self.state);
        let active_session_id = Arc::clone(&self.active_session_id);
        session.client.on_event(move |event| {
            if let Some(session) = weak.upgrade() {
                let lifecycle_event = SessionLifecycleEvent::from_dap(&event);
                let is_terminal_event = matches!(
                    lifecycle_event,
                    Some(
                        SessionLifecycleEvent::Exited
                            | SessionLifecycleEvent::Terminated
                            | SessionLifecycleEvent::Closed
                    )
                );
                handle_dap_event(&session, event);
                if is_terminal_event && session.terminal_claimed() {
                    reassign_active_after_terminal_in(
                        &state,
                        &active_session_id,
                        session.session_id(),
                    );
                }
                if let (Some(listener), Some(lifecycle_event)) = (&lifecycle, lifecycle_event) {
                    listener(&session, lifecycle_event);
                }
            }
        });
        {
            let mut state = lock(&self.state);
            state.sessions.insert(session.session_id, session.clone());
        }
        self.active_session_id
            .store(session.session_id, Ordering::SeqCst);
        session.emit_current();
    }

    fn sync_path_all_sessions(&self, path: &str) {
        for session in self.sessions_snapshot() {
            if session.ready_for_sync() {
                sync_source_file(&session, path);
            }
        }
    }

    /// Shifts persisted source breakpoints after a successful Hot Reload apply
    /// and sends setBreakpoints again for each changed file.
    pub(crate) fn shift_source_breakpoints_after_hot_reload(
        &self,
        updates: &[crate::debug::hot_reload::LineUpdateSource],
        hot_reload: &crate::debug::hot_reload::HotReloadSession,
        session_id: u64,
    ) {
        let paths = {
            let mut store = lock(&self.breakpoints);
            // The helper's updates come first: they follow a method that moved.
            let mut updates = updates.to_vec();
            updates.extend(hot_reload.committed_line_updates(session_id));
            let paths = store.shift_source_breakpoints(&updates, &hot_reload.edited_breakpoints());
            let committed: Vec<String> = hot_reload
                .committed_paths(session_id)
                .iter()
                .flat_map(|path| store.source_breakpoints_for_path(path))
                .map(|record| record.id)
                .collect();
            hot_reload.finish_commit(session_id, &committed);
            paths
        };
        if paths.is_empty() {
            return;
        }
        self.emit_idle_breakpoints(None);
        for path in paths {
            self.sync_path_all_sessions(&path);
        }
    }

    fn sync_all_breakpoints_all_sessions(&self, paths: &[String]) {
        for session in self.sessions_snapshot() {
            if !session.ready_for_sync() {
                continue;
            }
            let mut all_paths: BTreeSet<String> = {
                let store = lock(&self.breakpoints);
                store.source_paths().into_iter().collect()
            };
            all_paths.extend(paths.iter().cloned());
            all_paths.extend(session.read(|state| state.synced_paths.clone()));
            for path in all_paths {
                sync_source_file(&session, &path);
            }
            sync_function_breakpoints(&session);
        }
    }

    fn sync_functions_all_sessions(&self) {
        for session in self.sessions_snapshot() {
            if session.ready_for_sync() {
                sync_function_breakpoints(&session);
            }
        }
    }

    fn sync_exceptions_all_sessions(&self) {
        for session in self.sessions_snapshot() {
            if session.ready_for_sync() {
                sync_exception_filters(&session);
            }
        }
    }

    fn emit_idle_breakpoints(&self, warning: Option<String>) {
        let event = lock(&self.breakpoints).update_event(&self.workspace_path, None, warning);
        crate::events::dispatch(event);
    }

    pub fn toggle_source_breakpoint(&self, path: &str, line: u32) -> BreakpointToggleResult {
        self.toggle_source_breakpoint_noting(path, line, |_| {})
    }

    /// `added` runs for a new breakpoint while the store is still locked, so a
    /// Hot Reload line shift cannot come between the two.
    pub(crate) fn toggle_source_breakpoint_noting(
        &self,
        path: &str,
        line: u32,
        added: impl FnOnce(&BreakpointRecord),
    ) -> BreakpointToggleResult {
        // Read before locking the store: the two locks are never nested here.
        let active_session_id = self.active_session_id();
        let result = {
            let mut store = lock(&self.breakpoints);
            let result = store.toggle_source_breakpoint(path, line, active_session_id);
            if let BreakpointToggleResult::Added(record) = &result {
                added(record);
            }
            result
        };
        let record = result.clone().into_record();
        let warning = record.validation_error.clone();
        self.emit_idle_breakpoints(warning);
        if let Some(path) = record.canonical_path.as_deref() {
            self.sync_path_all_sessions(path);
        }
        result
    }

    pub fn upsert_source_breakpoint(&self, spec: SourceBreakpointSpec) -> BreakpointRecord {
        self.upsert_source_breakpoint_noting(spec, |_| {})
    }

    /// Like [`Self::toggle_source_breakpoint_noting`]; `placed` runs for a new
    /// breakpoint and for one moved to another line.
    pub(crate) fn upsert_source_breakpoint_noting(
        &self,
        spec: SourceBreakpointSpec,
        placed: impl FnOnce(&BreakpointRecord),
    ) -> BreakpointRecord {
        let record = {
            let mut store = lock(&self.breakpoints);
            let before = store.source_breakpoints_for_path(&spec.canonical_path);
            let record = store.upsert_source_breakpoint(spec);
            if !before.iter().any(|previous| {
                previous.id == record.id && previous.requested_line == record.requested_line
            }) {
                placed(&record);
            }
            record
        };
        let warning = record.validation_error.clone();
        self.emit_idle_breakpoints(warning);
        if let Some(path) = record.canonical_path.as_deref() {
            self.sync_path_all_sessions(path);
        }
        record
    }

    pub fn upsert_function_breakpoint(&self, spec: FunctionBreakpointSpec) -> BreakpointRecord {
        let record = {
            let mut store = lock(&self.breakpoints);
            store.upsert_function_breakpoint(spec)
        };
        let warning = record.validation_error.clone();
        self.emit_idle_breakpoints(warning);
        self.sync_functions_all_sessions();
        record
    }

    pub fn set_breakpoint_enabled(&self, id: &str, enabled: bool) -> Option<BreakpointRecord> {
        let record = {
            let mut store = lock(&self.breakpoints);
            store.set_breakpoint_enabled(id, enabled)
        }?;
        self.emit_idle_breakpoints(None);
        if record.kind == BreakpointKind::Function {
            self.sync_functions_all_sessions();
        } else if let Some(path) = record.canonical_path.as_deref() {
            self.sync_path_all_sessions(path);
        }
        Some(record)
    }

    pub fn set_all_breakpoints_enabled(&self, enabled: bool) -> Vec<BreakpointRecord> {
        let records = {
            let mut store = lock(&self.breakpoints);
            store.set_all_enabled(enabled)
        };
        self.emit_idle_breakpoints(None);
        let paths: Vec<String> = lock(&self.breakpoints).source_paths();
        self.sync_all_breakpoints_all_sessions(&paths);
        records
    }

    pub fn delete_breakpoint(&self, id: &str) -> bool {
        let removed = {
            let mut store = lock(&self.breakpoints);
            let record = store.get_breakpoint(id);
            let removed = store.delete_breakpoint(id);
            (removed, record)
        };
        let (removed, record) = removed;
        if removed {
            self.emit_idle_breakpoints(None);
            if let Some(record) = record {
                if record.kind == BreakpointKind::Function {
                    self.sync_functions_all_sessions();
                } else if let Some(path) = record.canonical_path {
                    self.sync_path_all_sessions(&path);
                }
            }
        }
        removed
    }

    pub fn delete_all_breakpoints(&self) -> usize {
        let (count, paths) = {
            let mut store = lock(&self.breakpoints);
            let paths = store.source_paths();
            let count = store.delete_all_breakpoints();
            (count, paths)
        };
        if count > 0 {
            self.emit_idle_breakpoints(None);
            self.sync_all_breakpoints_all_sessions(&paths);
        }
        count
    }

    /// Forgets an ended session, releasing its adapter client.
    pub(crate) fn remove_session(&self, session_id: u64) {
        let removed = lock(&self.state).sessions.remove(&session_id);
        if removed.is_some()
            && self
                .active_session_id
                .compare_exchange(session_id, 0, Ordering::SeqCst, Ordering::SeqCst)
                .is_ok()
        {
            self.reassign_active_after_terminal(session_id);
        }
    }

    pub fn search_breakpoints(&self, query: &str) -> Vec<BreakpointRecord> {
        lock(&self.breakpoints).search_breakpoints(query)
    }

    pub fn breakpoint_bindings(&self) -> Vec<BreakpointBinding> {
        lock(&self.breakpoints).bindings()
    }

    pub fn list_breakpoints(&self) -> Vec<BreakpointRecord> {
        lock(&self.breakpoints).breakpoints()
    }

    pub fn list_exception_rules(&self, search: &str) -> Vec<ExceptionRule> {
        lock(&self.exceptions).list_rules(search)
    }

    pub fn set_exception_rule(
        &self,
        exception_type: &str,
        break_when_thrown: bool,
        break_on_user_unhandled: bool,
    ) -> Result<ExceptionRule, String> {
        let rule = {
            let mut store = lock(&self.exceptions);
            store.set_rule(exception_type, break_when_thrown, break_on_user_unhandled)?
        };
        self.sync_exceptions_all_sessions();
        Ok(rule)
    }

    pub fn add_custom_exception_rule(&self, exception_type: &str) -> Result<ExceptionRule, String> {
        let rule = {
            let mut store = lock(&self.exceptions);
            store.add_custom_rule(exception_type)?
        };
        self.sync_exceptions_all_sessions();
        Ok(rule)
    }

    pub fn remove_custom_exception_rule(&self, exception_type: &str) -> Result<bool, String> {
        let removed = {
            let mut store = lock(&self.exceptions);
            store.remove_custom_rule(exception_type)?
        };
        if removed {
            self.sync_exceptions_all_sessions();
        }
        Ok(removed)
    }

    pub fn restore_default_exception_rules(&self) -> Vec<ExceptionRule> {
        let rules = {
            let mut store = lock(&self.exceptions);
            store.restore_defaults();
            store.all_rules()
        };
        self.sync_exceptions_all_sessions();
        rules
    }

    pub fn set_exception_category(
        &self,
        category: &str,
        break_when_thrown: bool,
        break_on_user_unhandled: bool,
    ) -> Vec<ExceptionRule> {
        let rules = {
            let mut store = lock(&self.exceptions);
            store.set_category(category, break_when_thrown, break_on_user_unhandled)
        };
        self.sync_exceptions_all_sessions();
        rules
    }

    pub fn set_break_when_thrown_for_type(
        &self,
        exception_type: &str,
        enabled: bool,
    ) -> Result<ExceptionRule, String> {
        let rule = {
            let mut store = lock(&self.exceptions);
            store.set_break_when_thrown_for_type(exception_type, enabled)?
        };
        self.sync_exceptions_all_sessions();
        Ok(rule)
    }

    // -----------------------------------------------------------------------
    // Launch / attach / restart
    // -----------------------------------------------------------------------

    pub fn launch_session(&self, request: DebugLaunchRequest) -> DebugStartResult {
        let launcher = lock(&self.launch_launcher).clone();
        let client = if let Some(launcher) = launcher {
            match launcher(&request, None) {
                Ok(client) => client,
                Err(message) => {
                    return DebugStartResult {
                        started: false,
                        session_id: None,
                        error_state: Some("failed".to_string()),
                        message,
                    };
                }
            }
        } else {
            let resolution = resolver::resolve_debugger(
                request.bundled_debugger_dir.as_deref().map(Path::new),
                request.bundled_hot_reload_dir.as_deref().map(Path::new),
            );
            if !resolution.available {
                return DebugStartResult {
                    started: false,
                    session_id: None,
                    error_state: Some(resolution.state),
                    message: resolution.message,
                };
            }
            let Some(program_path) = resolution.program_path.as_deref().map(PathBuf::from) else {
                return DebugStartResult {
                    started: false,
                    session_id: None,
                    error_state: Some(resolution.state),
                    message: resolution.message,
                };
            };
            match DapClient::spawn(
                &program_path,
                &["--interpreter=vscode".to_string()],
                Some(Path::new(&self.workspace_path)),
            ) {
                Ok(client) => client,
                Err(error) => {
                    return DebugStartResult {
                        started: false,
                        session_id: None,
                        error_state: Some("failed".to_string()),
                        message: format!(
                            "Could not start the debugger at {}: {error}",
                            program_path.display()
                        ),
                    };
                }
            }
        };

        let session_id = self.allocate_session_id();
        let preparer = lock(&self.launch_preparer).clone();
        let project_name = launch_project_name(&request);
        let process_name = launch_process_name(&request);
        let mut launch_args = build_launch_arguments(&request);
        // A failed terminal leaves the launch as it was, with input unsupported.
        let input = request
            .application_input
            .then(AppInput::open)
            .and_then(Result::ok);
        if let Some(input) = &input {
            let (program, args) = input.wrap(&request.program_path, &request.args);
            launch_args["program"] = json!(program);
            launch_args["args"] = json!(args);
        }
        let session = Arc::new(DebugSession::new(
            session_id,
            self.workspace_path.clone(),
            project_name,
            process_name,
            None,
            DebugSessionOwnership::Launched,
            Arc::new(client),
            Some(request.clone()),
            None,
            false,
            "Starting debug session...".to_string(),
            self.active_session_id.clone(),
            self.breakpoints.clone(),
            self.exceptions.clone(),
        ));
        *lock(&session.input) = input;
        self.insert_session(session.clone());
        if let Some(observer) = lock(&self.launch_observer).clone() {
            observer(&request, session_id);
        }

        let init_result = session.client.initialize("coreclr");
        let capabilities = match init_result {
            Ok(capabilities) => capabilities,
            Err(error) => {
                if session.is_stopping_or_terminal() || session.read(|state| state.stop_requested) {
                    let _ = session.wait_for_snapshot(
                        |snapshot| matches!(snapshot.stage, Exited | Failed),
                        Duration::from_secs(2),
                    );
                    return DebugStartResult {
                        started: false,
                        session_id: Some(session_id),
                        error_state: Some("stopped".to_string()),
                        message: "Debugging was stopped during startup.".to_string(),
                    };
                }
                let message = format!("Debug adapter initialize failed: {error}");
                session.finalize_terminal(
                    Failed,
                    "Could not start the debugger.".to_string(),
                    Some(message.clone()),
                    None,
                );
                return DebugStartResult {
                    started: false,
                    session_id: Some(session_id),
                    error_state: Some("failed".to_string()),
                    message,
                };
            }
        };
        let supports_hot_reload = request.hot_reload_enabled && capabilities.supports_mink_hot_reload;
        let hot_reload_prepared = supports_hot_reload
            && preparer.is_some_and(|preparer| preparer(&request, session_id));
        let hot_reload_supported = supports_hot_reload && hot_reload_prepared;
        session.set_capabilities(capabilities);
        session.mutate(|state| {
            state.hot_reload_supported = hot_reload_supported;
        });
        if supports_hot_reload {
            launch_args["minkHotReload"] = json!(true);
        }
        if session.is_stopping_or_terminal() || session.read(|state| state.stop_requested) {
            let _ = session.wait_for_snapshot(
                |snapshot| matches!(snapshot.stage, Exited | Failed),
                Duration::from_secs(2),
            );
            return DebugStartResult {
                started: false,
                session_id: Some(session_id),
                error_state: Some("stopped".to_string()),
                message: "Debugging was stopped during startup.".to_string(),
            };
        }
        match session.client.launch(launch_args) {
            Ok(()) => {
                session.mutate(|state| {
                    state.launch_completed = true;
                });
                maybe_send_configuration_done(&session);
                self.finish_startup(session, session_id)
            }
            Err(error) => {
                if session.is_stopping_or_terminal() || session.read(|state| state.stop_requested) {
                    let _ = session.wait_for_snapshot(
                        |snapshot| matches!(snapshot.stage, Exited | Failed),
                        Duration::from_secs(2),
                    );
                    return DebugStartResult {
                        started: false,
                        session_id: Some(session_id),
                        error_state: Some("stopped".to_string()),
                        message: "Debugging was stopped during startup.".to_string(),
                    };
                }
                let message = format!("Debug adapter launch failed: {error}");
                session.finalize_terminal(
                    Failed,
                    "Could not launch the debuggee.".to_string(),
                    Some(message.clone()),
                    None,
                );
                DebugStartResult {
                    started: false,
                    session_id: Some(session_id),
                    error_state: Some("failed".to_string()),
                    message,
                }
            }
        }
    }

    fn finish_startup(&self, session: Arc<DebugSession>, session_id: u64) -> DebugStartResult {
        let outcome = session.wait_state(STARTUP_TIMEOUT, |state| {
            if state.configuration_done_completed {
                return Some(Ok(state.stage));
            }
            if state.stop_requested || matches!(state.stage, Stopping | Exited | Failed) {
                return Some(Err(state.stage));
            }
            None
        });
        match outcome {
            Some(Ok(stage)) => DebugStartResult {
                started: true,
                session_id: Some(session_id),
                error_state: None,
                message: if matches!(stage, Exited) {
                    "Debugging session ended.".to_string()
                } else {
                    "Debugging started.".to_string()
                },
            },
            Some(Err(stage)) => {
                let stopping = session.read(|state| state.stop_requested);
                if !stopping && matches!(stage, Exited) {
                    DebugStartResult {
                        started: true,
                        session_id: Some(session_id),
                        error_state: None,
                        message: "Debugging session ended.".to_string(),
                    }
                } else if stopping {
                    DebugStartResult {
                        started: false,
                        session_id: Some(session_id),
                        error_state: Some("stopped".to_string()),
                        message: "Debugging was stopped during startup.".to_string(),
                    }
                } else {
                    let error = session
                        .read(|state| state.error_message.clone())
                        .unwrap_or_else(|| "Debugger startup failed.".to_string());
                    DebugStartResult {
                        started: false,
                        session_id: Some(session_id),
                        error_state: Some("failed".to_string()),
                        message: error,
                    }
                }
            }
            None => {
                let error_message = "Timed out waiting for the debug adapter to finish startup.";
                session.finalize_terminal(
                    Failed,
                    "Debugger startup timed out.".to_string(),
                    Some(error_message.to_string()),
                    None,
                );
                DebugStartResult {
                    started: false,
                    session_id: Some(session_id),
                    error_state: Some("failed".to_string()),
                    message: error_message.to_string(),
                }
            }
        }
    }

    pub fn attach_session(&self, request: DebugAttachRequest) -> DebugStartResult {
        let process_info = match processes::verify_process_attachable(request.pid) {
            Ok(info) => info,
            Err(message) => {
                return DebugStartResult {
                    started: false,
                    session_id: None,
                    error_state: Some("not-attachable".to_string()),
                    message,
                };
            }
        };
        let launcher = lock(&self.attach_launcher).clone();
        let client = if let Some(launcher) = launcher {
            match launcher(&request, None) {
                Ok(client) => client,
                Err(message) => {
                    return DebugStartResult {
                        started: false,
                        session_id: None,
                        error_state: Some("failed".to_string()),
                        message,
                    };
                }
            }
        } else {
            let resolution = resolver::resolve_debugger(
                request.bundled_debugger_dir.as_deref().map(Path::new),
                None,
            );
            if !resolution.available {
                return DebugStartResult {
                    started: false,
                    session_id: None,
                    error_state: Some(resolution.state),
                    message: resolution.message,
                };
            }
            let Some(program_path) = resolution.program_path.as_deref().map(PathBuf::from) else {
                return DebugStartResult {
                    started: false,
                    session_id: None,
                    error_state: Some(resolution.state),
                    message: resolution.message,
                };
            };
            match DapClient::spawn(
                &program_path,
                &["--interpreter=vscode".to_string()],
                Some(Path::new(&self.workspace_path)),
            ) {
                Ok(client) => client,
                Err(error) => {
                    return DebugStartResult {
                        started: false,
                        session_id: None,
                        error_state: Some("failed".to_string()),
                        message: format!(
                            "Could not start the debugger at {}: {error}",
                            program_path.display()
                        ),
                    };
                }
            }
        };

        let process_name = request
            .process_name
            .as_deref()
            .map(str::trim)
            .filter(|name| !name.is_empty())
            .map(str::to_string)
            .unwrap_or_else(|| process_info.name.clone());
        let project_name = process_name.clone();
        let attach_args = build_attach_arguments(&request);
        let session_id = self.allocate_session_id();
        let session = Arc::new(DebugSession::new(
            session_id,
            self.workspace_path.clone(),
            project_name,
            process_name,
            Some(request.pid),
            DebugSessionOwnership::Attached,
            Arc::new(client),
            None,
            Some(request.clone()),
            false,
            format!("Attaching to process {}...", request.pid),
            self.active_session_id.clone(),
            self.breakpoints.clone(),
            self.exceptions.clone(),
        ));
        self.insert_session(session.clone());

        let capabilities = match session.client.initialize("coreclr") {
            Ok(capabilities) => capabilities,
            Err(error) => {
                if session.is_stopping_or_terminal() || session.read(|state| state.stop_requested) {
                    let _ = session.wait_for_snapshot(
                        |snapshot| matches!(snapshot.stage, Exited | Failed),
                        Duration::from_secs(2),
                    );
                    return DebugStartResult {
                        started: false,
                        session_id: Some(session_id),
                        error_state: Some("stopped".to_string()),
                        message: "Attachment was stopped during startup.".to_string(),
                    };
                }
                let message = format!("Debug adapter initialize failed: {error}");
                session.finalize_terminal(
                    Failed,
                    "Could not start the debugger.".to_string(),
                    Some(message.clone()),
                    None,
                );
                return DebugStartResult {
                    started: false,
                    session_id: Some(session_id),
                    error_state: Some("failed".to_string()),
                    message,
                };
            }
        };
        session.set_capabilities(capabilities);
        if session.is_stopping_or_terminal() || session.read(|state| state.stop_requested) {
            let _ = session.wait_for_snapshot(
                |snapshot| matches!(snapshot.stage, Exited | Failed),
                Duration::from_secs(2),
            );
            return DebugStartResult {
                started: false,
                session_id: Some(session_id),
                error_state: Some("stopped".to_string()),
                message: "Attachment was stopped during startup.".to_string(),
            };
        }
        match session.client.attach(attach_args) {
            Ok(()) => {
                session.mutate(|state| {
                    state.launch_completed = true;
                });
                maybe_send_configuration_done(&session);
                self.finish_startup(session, session_id)
            }
            Err(error) => {
                if session.is_stopping_or_terminal() || session.read(|state| state.stop_requested) {
                    let _ = session.wait_for_snapshot(
                        |snapshot| matches!(snapshot.stage, Exited | Failed),
                        Duration::from_secs(2),
                    );
                    return DebugStartResult {
                        started: false,
                        session_id: Some(session_id),
                        error_state: Some("stopped".to_string()),
                        message: "Attachment was stopped during startup.".to_string(),
                    };
                }
                let message = format!("Debug adapter attach failed: {error}");
                session.finalize_terminal(
                    Failed,
                    "Could not attach to the process.".to_string(),
                    Some(message.clone()),
                    None,
                );
                DebugStartResult {
                    started: false,
                    session_id: Some(session_id),
                    error_state: Some("failed".to_string()),
                    message,
                }
            }
        }
    }

    pub fn restart_session(&self, session_id: u64) -> Result<DebugStartResult, String> {
        let session = self
            .get_session(session_id)
            .ok_or_else(|| format!("Debug session {session_id} not found."))?;
        if session.ownership == DebugSessionOwnership::Attached {
            return Err(
                "Restart is disabled for attached debug sessions. Detach and attach again instead."
                    .to_string(),
            );
        }
        let Some(launch_request) = session.launch_request.clone() else {
            return Err("This debug session has no launch request to restart.".to_string());
        };
        if !session.is_terminal() {
            let _ = self.stop_session_internal(session_id, Some("to restart"));
        }
        // Ensure the previous launched debuggee/adapter group is fully gone.
        session.client.shutdown(true);
        lock(&self.breakpoints).clear_transient_stop(session_id);
        Ok(self.launch_session(launch_request))
    }

    // -----------------------------------------------------------------------
    // Stop / detach / execute
    // -----------------------------------------------------------------------

    pub fn stop_session(&self, session_id: u64) -> Result<bool, String> {
        self.stop_session_internal(session_id, None)
    }

    fn stop_session_internal(
        &self,
        session_id: u64,
        reason_suffix: Option<&str>,
    ) -> Result<bool, String> {
        let session = self
            .get_session(session_id)
            .ok_or_else(|| format!("Debug session {session_id} not found."))?;
        if session.terminal_claimed.load(Ordering::SeqCst) {
            return Ok(false);
        }
        let suffix = reason_suffix
            .map(|reason| {
                if reason.starts_with("because") || reason.starts_with('(') {
                    format!(" {reason}")
                } else {
                    format!(" to {reason}")
                }
            })
            .unwrap_or_default();
        let stopping_snapshot = session.mutate(|state| {
            if matches!(state.stage, Stopping | Exited | Failed) {
                return None;
            }
            state.stop_requested = true;
            state.active_step = None;
            state.run_to_frame = None;
            state.pause_pending = false;
            state.stage = Stopping;
            state.in_flight_command = None;
            state.summary_message = format!("Stopping debug session{suffix}...");
            Some(session.snapshot_from(state))
        });
        if stopping_snapshot.is_none() && session.terminal_claimed.load(Ordering::SeqCst) {
            return Ok(false);
        }
        if let Some(snapshot) = stopping_snapshot {
            crate::events::dispatch(snapshot);
        }
        session.clear_transient_only();
        session.cleanup_started.store(true, Ordering::SeqCst);
        let terminate_debuggee = session.ownership == DebugSessionOwnership::Launched;
        session.client.shutdown(terminate_debuggee);
        let summary = if terminate_debuggee {
            format!("Debugging stopped{suffix}.")
        } else {
            format!("Debugging stopped{suffix}; target process left running.")
        };
        session.finalize_terminal(Exited, summary, None, None);
        self.reassign_active_after_terminal(session_id);
        Ok(true)
    }

    pub fn detach_session(&self, session_id: u64) -> Result<bool, String> {
        self.detach_session_internal(session_id, None)
    }

    fn detach_session_internal(
        &self,
        session_id: u64,
        reason_suffix: Option<&str>,
    ) -> Result<bool, String> {
        let session = self
            .get_session(session_id)
            .ok_or_else(|| format!("Debug session {session_id} not found."))?;
        if session.terminal_claimed.load(Ordering::SeqCst) {
            return Ok(false);
        }
        let suffix = reason_suffix
            .map(|reason| {
                if reason.starts_with("because") || reason.starts_with('(') {
                    format!(" {reason}")
                } else {
                    format!(" to {reason}")
                }
            })
            .unwrap_or_default();
        let stopping_snapshot = session.mutate(|state| {
            if matches!(state.stage, Stopping | Exited | Failed) {
                return None;
            }
            state.stop_requested = true;
            state.active_step = None;
            state.run_to_frame = None;
            state.pause_pending = false;
            state.stage = Stopping;
            state.in_flight_command = None;
            state.summary_message = format!("Detaching from process{suffix}...");
            Some(session.snapshot_from(state))
        });
        if let Some(snapshot) = stopping_snapshot {
            crate::events::dispatch(snapshot);
        }
        session.clear_transient_only();
        session.cleanup_started.store(true, Ordering::SeqCst);
        session.client.shutdown(false);
        session.finalize_terminal(
            Exited,
            format!("Detached{suffix}; target process left running."),
            None,
            None,
        );
        self.reassign_active_after_terminal(session_id);
        Ok(true)
    }

    pub fn shutdown_all(&self, reason: &str) -> Vec<DebugSessionSnapshot> {
        let sessions = self.sessions_snapshot();
        for session in &sessions {
            if session.terminal_claimed.load(Ordering::SeqCst) {
                continue;
            }
            if session.ownership == DebugSessionOwnership::Launched {
                let _ = self.stop_session_internal(session.session_id, Some(reason));
            } else {
                let _ = self.detach_session_internal(session.session_id, Some(reason));
            }
        }
        let mut store = lock(&self.breakpoints);
        store.clear_all_transient_stops();
        drop(store);
        let mut snapshots: Vec<DebugSessionSnapshot> = sessions
            .into_iter()
            .filter_map(|session| self.get_session(session.session_id))
            .map(|session| session.snapshot())
            .collect();
        snapshots.sort_by_key(|snapshot| snapshot.session_id);
        snapshots
    }

    fn reassign_active_after_terminal(&self, terminated_id: u64) {
        reassign_active_after_terminal_in(&self.state, &self.active_session_id, terminated_id);
    }

    pub fn continue_session(&self, session_id: u64) -> Result<bool, String> {
        let session = self.require_session(session_id)?;
        let previous_stage = session.stage();
        let Some((thread_id, token)) = begin_resume(&session, "continue")? else {
            return Ok(false);
        };
        let result = resolve_thread_id(&session, thread_id).and_then(|thread_id| {
            session
                .client
                .continue_execution(thread_id)
                .map_err(|error| error.to_string())
        });
        match result {
            Ok(_) => {
                session.on_command_accepted(token);
                Ok(true)
            }
            Err(message) => {
                let error = DapError::RequestFailed {
                    command: "continue".to_string(),
                    message: message.clone(),
                };
                session.on_command_error(token, previous_stage, &error);
                Err(message)
            }
        }
    }

    pub fn pause_session(&self, session_id: u64) -> Result<bool, String> {
        let session = self.require_session(session_id)?;
        let previous_stage = session.stage();
        let (thread_id, token) = {
            let mut state = lock(&session.state);
            if state.stage != Running || state.in_flight_command.is_some() || state.stop_requested {
                return Ok(false);
            }
            state.in_flight_command = Some("pause".to_string());
            state.command_token += 1;
            state.pause_pending = true;
            state.summary_message = "Pausing execution...".to_string();
            let thread_id = state.active_thread_id;
            let token = state.command_token;
            drop(state);
            session.state_cv.notify_all();
            session.emit_current();
            (thread_id, token)
        };
        let thread_id = match resolve_thread_id(&session, thread_id) {
            Ok(thread_id) => thread_id,
            Err(message) => {
                session.on_command_error(
                    token,
                    previous_stage,
                    &DapError::RequestFailed {
                        command: "pause".to_string(),
                        message: message.clone(),
                    },
                );
                return Err(message);
            }
        };
        match session.client.pause(thread_id) {
            Ok(()) => {
                session.on_command_accepted(token);
                Ok(true)
            }
            Err(error) => {
                session.on_command_error(token, previous_stage, &error);
                Err(error.to_string())
            }
        }
    }

    pub fn step_into(&self, session_id: u64) -> Result<bool, String> {
        self.step_command(session_id, "stepIn", "stepIn")
    }

    pub fn step_over(&self, session_id: u64) -> Result<bool, String> {
        self.step_command(session_id, "stepOver", "next")
    }

    pub fn step_out(&self, session_id: u64) -> Result<bool, String> {
        self.step_command(session_id, "stepOut", "stepOut")
    }

    pub fn run_to_frame(&self, session_id: u64, frame_id: i64) -> Result<bool, String> {
        let session = self.require_session(session_id)?;
        let (previous_stage, stop_generation) = {
            let state = lock(&session.state);
            if state.stage != Paused || state.in_flight_command.is_some() || state.stop_requested {
                return Ok(false);
            }
            (state.stage, state.stop_generation)
        };
        let target = resolve_run_to_frame_target(&session, frame_id)?;
        let Some((thread_id, token)) = begin_run_to_frame(&session, target, stop_generation)?
        else {
            return Ok(false);
        };
        match session.client.step_out(thread_id) {
            Ok(()) => {
                session.on_command_accepted(token);
                Ok(true)
            }
            Err(error) => {
                session.on_command_error(token, previous_stage, &error);
                Err(error.to_string())
            }
        }
    }

    fn step_command(
        &self,
        session_id: u64,
        in_flight_name: &str,
        wire_command: &str,
    ) -> Result<bool, String> {
        let session = self.require_session(session_id)?;
        let previous_stage = session.stage();
        let Some((thread_id, token)) = begin_resume(&session, in_flight_name)? else {
            return Ok(false);
        };
        let thread_id = match resolve_thread_id(&session, thread_id) {
            Ok(thread_id) => thread_id,
            Err(message) => {
                session.on_command_error(
                    token,
                    previous_stage,
                    &DapError::RequestFailed {
                        command: wire_command.to_string(),
                        message: message.clone(),
                    },
                );
                return Err(message);
            }
        };
        let result = match wire_command {
            "stepIn" => session.client.step_in(thread_id),
            "stepOut" => session.client.step_out(thread_id),
            _ => session.client.next(thread_id),
        };
        match result {
            Ok(()) => {
                session.on_command_accepted(token);
                Ok(true)
            }
            Err(error) => {
                session.on_command_error(token, previous_stage, &error);
                Err(error.to_string())
            }
        }
    }

    pub fn run_to_location(
        &self,
        session_id: u64,
        canonical_path: &str,
        line: u32,
    ) -> Result<bool, String> {
        if line == 0 {
            return Err("Run to cursor line must be 1 or greater.".to_string());
        }
        if canonical_path.trim().is_empty() {
            return Err("Run to cursor path cannot be empty.".to_string());
        }
        let session = self.require_session(session_id)?;
        let previous_stage = session.stage();
        {
            let state = lock(&session.state);
            if state.stage != Paused || state.in_flight_command.is_some() || state.stop_requested {
                return Ok(false);
            }
        }
        let canonical = canonicalize_or_normalize(canonical_path);
        let payload = {
            let mut store = lock(&session.breakpoints);
            store.set_transient_stop(session_id, &canonical, line);
            store.build_source_payload_for_session(session_id, &canonical)
        };
        session.mutate(|state| {
            state.synced_paths.insert(canonical.clone());
        });
        let requests = payload.requests();
        let dap_breakpoints = match session.client.set_breakpoints(&canonical, &requests) {
            Ok(breakpoints) => breakpoints,
            Err(error) => {
                session.clear_transient_only();
                return Err(format!("Could not set run-to-cursor location: {error}"));
            }
        };
        {
            let mut store = lock(&session.breakpoints);
            store.apply_adapter_source_response(session_id, &canonical, &dap_breakpoints);
            let event = store.update_event(&session.workspace_path, Some(session_id), None);
            drop(store);
            crate::events::dispatch(event);
        }
        let Some((thread_id, token)) = begin_resume(&session, "runToLocation")? else {
            clear_transient_and_resync(&session);
            return Ok(false);
        };
        let thread_id = match resolve_thread_id(&session, thread_id) {
            Ok(thread_id) => thread_id,
            Err(message) => {
                clear_transient_and_resync(&session);
                session.on_command_error(
                    token,
                    previous_stage,
                    &DapError::RequestFailed {
                        command: "continue".to_string(),
                        message: message.clone(),
                    },
                );
                return Err(message);
            }
        };
        match session.client.continue_execution(thread_id) {
            Ok(_) => {
                session.on_command_accepted(token);
                Ok(true)
            }
            Err(error) => {
                clear_transient_and_resync(&session);
                session.on_command_error(token, previous_stage, &error);
                Err(error.to_string())
            }
        }
    }

    pub fn select_active_session(&self, session_id: u64) -> Result<DebugSessionSnapshot, String> {
        let session = self.require_session(session_id)?;
        self.active_session_id.store(session_id, Ordering::SeqCst);
        let snapshot = session.mutate(|state| {
            state.has_unseen_background_stop = false;
            session.snapshot_from(state)
        });
        crate::events::dispatch(snapshot.clone());
        Ok(snapshot)
    }

    pub fn active_session_id(&self) -> Option<u64> {
        let id = self.active_session_id.load(Ordering::SeqCst);
        if id == 0 { None } else { Some(id) }
    }

    pub fn active_session_snapshot(&self) -> Option<DebugSessionSnapshot> {
        self.active_session_id()
            .and_then(|id| self.get_session(id))
            .map(|session| session.snapshot())
    }

    pub fn list_sessions(&self) -> Vec<DebugSessionSnapshot> {
        let mut snapshots: Vec<DebugSessionSnapshot> = lock(&self.state)
            .sessions
            .values()
            .map(|session| session.snapshot())
            .collect();
        snapshots.sort_by_key(|snapshot| snapshot.session_id);
        snapshots
    }

    pub fn get_session(&self, session_id: u64) -> Option<Arc<DebugSession>> {
        lock(&self.state).sessions.get(&session_id).cloned()
    }

    pub fn session_snapshot(&self, session_id: u64) -> Option<DebugSessionSnapshot> {
        self.get_session(session_id)
            .map(|session| session.snapshot())
    }

    pub fn get_client(&self, session_id: u64) -> Option<Arc<DapClient>> {
        self.get_session(session_id)
            .map(|session| session.client.clone())
    }

    fn require_session(&self, session_id: u64) -> Result<Arc<DebugSession>, String> {
        self.get_session(session_id)
            .ok_or_else(|| format!("Debug session {session_id} not found."))
    }
}

// ---------------------------------------------------------------------------
// Launch/attach helpers and gating utilities
// ---------------------------------------------------------------------------

fn launch_project_name(request: &DebugLaunchRequest) -> String {
    Path::new(&request.project_path)
        .file_stem()
        .and_then(|name| name.to_str())
        .filter(|name| !name.is_empty())
        .or_else(|| {
            Path::new(&request.target_path)
                .file_stem()
                .and_then(|name| name.to_str())
                .filter(|name| !name.is_empty())
        })
        .unwrap_or("Debug Target")
        .to_string()
}

fn launch_process_name(request: &DebugLaunchRequest) -> String {
    Path::new(&request.program_path)
        .file_stem()
        .and_then(|name| name.to_str())
        .filter(|name| !name.is_empty())
        .or_else(|| {
            Path::new(&request.target_path)
                .file_stem()
                .and_then(|name| name.to_str())
                .filter(|name| !name.is_empty())
        })
        .unwrap_or("Debug Target")
        .to_string()
}

fn build_launch_arguments(request: &DebugLaunchRequest) -> Value {
    let mut env = Map::new();
    for variable in &request.env {
        let key = variable.key.trim();
        if !key.is_empty() {
            env.insert(key.to_string(), json!(variable.value));
        }
    }
    if !env
        .keys()
        .any(|key| key.eq_ignore_ascii_case("ASPNETCORE_URLS"))
        && let Some(application_url) = request
            .application_url
            .as_deref()
            .map(str::trim)
            .filter(|value| !value.is_empty())
    {
        env.insert(
            "ASPNETCORE_URLS".to_string(),
            json!(application_url),
        );
    }
    let mut arguments = Map::new();
    arguments.insert("program".to_string(), json!(request.program_path));
    arguments.insert("args".to_string(), json!(request.args));
    arguments.insert("cwd".to_string(), json!(request.working_dir));
    arguments.insert("env".to_string(), Value::Object(env));
    arguments.insert("stopAtEntry".to_string(), json!(request.stop_at_entry));
    arguments.insert("justMyCode".to_string(), json!(request.just_my_code));
    arguments.insert(
        "enableStepFiltering".to_string(),
        json!(request.step_over_properties_and_operators),
    );
    Value::Object(arguments)
}

fn build_attach_arguments(request: &DebugAttachRequest) -> Value {
    json!({
        "processId": request.pid,
        "justMyCode": request.just_my_code,
        "enableStepFiltering": request.step_over_properties_and_operators,
    })
}

fn resolve_thread_id(session: &DebugSession, existing: Option<i64>) -> Result<i64, String> {
    if let Some(thread_id) = existing
        && thread_id != 0
    {
        return Ok(thread_id);
    }
    session
        .client
        .threads()
        .map_err(|error| error.to_string())?
        .into_iter()
        .next()
        .map(|thread| thread.id)
        .ok_or_else(|| "No active debug thread is available.".to_string())
}

fn reassign_active_after_terminal_in(
    state: &Mutex<ManagerState>,
    active_session_id: &AtomicU64,
    terminated_id: u64,
) {
    let active = active_session_id.load(Ordering::SeqCst);
    if active != 0 && active != terminated_id {
        return;
    }
    let replacement = {
        let guard = lock(state);
        guard
            .sessions
            .values()
            .find(|session| {
                session.session_id != terminated_id && !matches!(session.stage(), Exited | Failed)
            })
            .cloned()
    };
    match replacement {
        Some(session) => {
            active_session_id.store(session.session_id, Ordering::SeqCst);
            let cleared = session.mutate(|session_state| {
                if session_state.has_unseen_background_stop {
                    session_state.has_unseen_background_stop = false;
                    Some(session.snapshot_from(session_state))
                } else {
                    None
                }
            });
            if let Some(snapshot) = cleared {
                crate::events::dispatch(snapshot);
            }
        }
        None => {
            active_session_id.store(0, Ordering::SeqCst);
        }
    }
}

/// Returns the thread to resume and the token of this command.
fn begin_resume(
    session: &DebugSession,
    in_flight: &str,
) -> Result<Option<(Option<i64>, u64)>, String> {
    begin_resume_inner(session, in_flight, None)
}

fn begin_run_to_frame(
    session: &DebugSession,
    target: RunToFrameTarget,
    expected_stop_generation: u64,
) -> Result<Option<(i64, u64)>, String> {
    let Some((thread_id, token)) = begin_resume_inner(
        session,
        "runToFrame",
        Some((target, expected_stop_generation)),
    )?
    else {
        return Ok(None);
    };
    let thread_id =
        thread_id.ok_or_else(|| "The target debug thread is not available.".to_string())?;
    Ok(Some((thread_id, token)))
}

fn begin_resume_inner(
    session: &DebugSession,
    in_flight: &str,
    run_to_frame: Option<(RunToFrameTarget, u64)>,
) -> Result<Option<(Option<i64>, u64)>, String> {
    let mut state = lock(&session.state);
    if state.stage != Paused
        || state.in_flight_command.is_some()
        || state.stop_requested
        || matches!(state.stage, Stopping | Exited | Failed)
    {
        return Ok(None);
    }
    if let Some((_, expected_stop_generation)) = run_to_frame
        && state.stop_generation != expected_stop_generation
    {
        return Ok(None);
    }
    let thread_id = match run_to_frame {
        Some((target, _)) => {
            state.active_thread_id = Some(target.thread_id);
            Some(target.thread_id)
        }
        None => state.active_thread_id,
    };
    state.run_to_frame = run_to_frame.map(|(target, _)| target);
    state.in_flight_command = Some(in_flight.to_string());
    state.command_token += 1;
    let token = state.command_token;
    state.active_step = (in_flight != "continue").then(|| in_flight.to_string());
    state.pause_pending = false;
    state.stage = Running;
    state.stop_generation += 1;
    state.last_resumed_at = Some(Instant::now());
    state.last_elapsed_ms = None;
    state.stop_reason = None;
    state.active_frame_id = None;
    state.current_file = None;
    state.current_line = None;
    state.current_column = None;
    state.error_message = None;
    state.summary_message = match in_flight {
        "continue" => "Resuming execution...".to_string(),
        "runToLocation" | "runToFrame" => "Running to cursor location...".to_string(),
        other => format!("Stepping ({other})..."),
    };
    let snapshot = session.snapshot_from(&state);
    drop(state);
    session.state_cv.notify_all();
    crate::events::dispatch(snapshot);
    session.emit_lifecycle(SessionLifecycleEvent::Running);
    Ok(Some((thread_id, token)))
}

// Keep compiler warnings quiet for fields retained for API surface.
#[allow(dead_code)]
fn session_debug_label(session: &DebugSession) -> String {
    format!(
        "{}:{}",
        session.process_name(),
        session
            .pid()
            .map(|pid| pid.to_string())
            .unwrap_or_else(|| "-".to_string())
    )
}
