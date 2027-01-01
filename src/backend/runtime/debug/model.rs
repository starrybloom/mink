//! Public UniFFI models for Milestone #19: debugger resolution/status,
//! sessions, breakpoints, exception settings, inspection, historical
//! snapshots, diagnostic tools, profiler/memory snapshots, and Hot Reload.

// ---------------------------------------------------------------------------
// Debugger resolution & status
// ---------------------------------------------------------------------------

/// Availability and resolution details for the bundled .NET debugger and
/// Hot Reload helpers.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct DebugAdapterResolution {
    pub available: bool,
    pub program_path: Option<String>,
    pub source: String,
    pub version: Option<String>,
    pub hot_reload_dir: Option<String>,
    pub state: String,
    pub message: String,
}

/// One environment variable passed to a launched debuggee.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct DebugEnvVar {
    pub key: String,
    pub value: String,
}

/// Request to launch a .NET project under the debugger.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct DebugLaunchRequest {
    pub project_path: String,
    pub target_path: String,
    pub program_path: String,
    pub working_dir: String,
    pub args: Vec<String>,
    pub env: Vec<DebugEnvVar>,
    pub configuration: String,
    pub framework: Option<String>,
    pub profile_name: Option<String>,
    pub stop_at_entry: bool,
    pub just_my_code: bool,
    pub step_over_properties_and_operators: bool,
    pub hot_reload_enabled: bool,
    pub diagnostic_tools_enabled: bool,
    pub bundled_debugger_dir: Option<String>,
    pub bundled_hot_reload_dir: Option<String>,
    /// Give the target a standard input that `debug_send_input` writes to (#542).
    #[uniffi(default = false)]
    pub application_input: bool,
    /// Immutable launch profile metadata used for web debugging (#825).
    #[uniffi(default = None)]
    pub application_url: Option<String>,
    #[uniffi(default = false)]
    pub launch_browser: bool,
    #[uniffi(default = None)]
    pub launch_url: Option<String>,
}

/// Request to attach the debugger to an already running local .NET process.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct DebugAttachRequest {
    pub pid: u32,
    pub process_name: Option<String>,
    pub just_my_code: bool,
    pub step_over_properties_and_operators: bool,
    pub diagnostic_tools_enabled: bool,
    pub bundled_debugger_dir: Option<String>,
}

/// Outcome of asking to start a debug session.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct DebugStartResult {
    pub started: bool,
    pub session_id: Option<u64>,
    pub error_state: Option<String>,
    pub message: String,
}

/// Phase of browser launch and HTTPS certificate recovery for a web debug
/// session (#825).
#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum DebugWebLaunchPhase {
    Waiting,
    Opened,
    Disabled,
    Failed,
    UntrustedCertificate,
    MissingCertificate,
}

/// One session-scoped web debugging readiness/HTTPS recovery snapshot (#825).
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct DebugWebLaunchSnapshot {
    pub session_id: u64,
    pub phase: DebugWebLaunchPhase,
    /// Resolved, validated HTTP(S) URL when one is selected.
    pub url: Option<String>,
    /// Clear non-blocking status/recovery text for inline display.
    pub message: String,
    /// Manual recovery command for missing/untrusted certificates.
    pub recovery_command: Option<String>,
}

// ---------------------------------------------------------------------------
// Process listing (#117)
// ---------------------------------------------------------------------------

/// One local process discovered for attach (#117).
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct LocalProcessInfo {
    pub pid: u32,
    pub name: String,
    pub command_line: String,
    pub architecture: String,
    pub is_dotnet: bool,
    pub diagnostic_socket_path: Option<String>,
    pub user: String,
}

// ---------------------------------------------------------------------------
// Session lifecycle (#116, #117, #122, #126)
// ---------------------------------------------------------------------------

/// Whether the debugger launched the target or attached to an existing one.
#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum DebugSessionOwnership {
    Launched,
    Attached,
}

/// Lifecycle stage of a debug session.
#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum DebugSessionStage {
    Ready,
    Starting,
    Running,
    Paused,
    Stopping,
    Exited,
    Failed,
}

/// Why the debuggee stopped.
#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum DebugStopReason {
    Entry,
    Breakpoint,
    FunctionBreakpoint,
    Step,
    Pause,
    Exception,
    RunToCursor,
    Other,
}

/// Immutable snapshot of the active debug session shown in the debug UI.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct DebugSessionSnapshot {
    pub workspace_path: String,
    pub session_id: u64,
    pub project_name: String,
    pub process_name: String,
    pub pid: Option<u32>,
    pub ownership: DebugSessionOwnership,
    pub stage: DebugSessionStage,
    pub stop_generation: u64,
    pub stop_reason: Option<DebugStopReason>,
    pub active_thread_id: Option<i64>,
    pub active_frame_id: Option<i64>,
    pub current_file: Option<String>,
    pub current_line: Option<u32>,
    pub current_column: Option<u32>,
    pub elapsed_since_resume_ms: Option<u64>,
    /// Request sent to the adapter and not yet accepted or rejected.
    pub in_flight_command: Option<String>,
    /// Step or Run to Cursor still running; cleared by the next stop (#840).
    #[uniffi(default = None)]
    pub active_step: Option<String>,
    pub hot_reload_supported: bool,
    pub function_breakpoints_supported: bool,
    pub exception_filters_supported: bool,
    pub set_variable_supported: bool,
    pub summary_message: String,
    pub error_message: Option<String>,
    pub has_unseen_background_stop: bool,
}

// ---------------------------------------------------------------------------
// Breakpoints (#118, #119, #120, #821, #822)
// ---------------------------------------------------------------------------

/// Whether a breakpoint is bound to a source line or a function name.
#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum BreakpointKind {
    Source,
    Function,
}

/// Verification state reported by the debug adapter for one breakpoint.
#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum BreakpointVerificationState {
    Pending,
    Verified,
    Unbound,
    Warning,
    Rejected,
    Disabled,
}

/// Conditional hit-count comparison operator.
#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum HitCountOperator {
    Equal,
    GreaterOrEqual,
    MultipleOf,
}

/// Source breakpoint request payload.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct SourceBreakpointSpec {
    pub id: Option<String>,
    pub canonical_path: String,
    pub requested_line: u32,
    pub enabled: bool,
    pub condition: Option<String>,
    pub hit_count_operator: Option<HitCountOperator>,
    pub hit_count_value: Option<u32>,
}

/// Function breakpoint request payload.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct FunctionBreakpointSpec {
    pub id: Option<String>,
    pub function_name: String,
    pub enabled: bool,
    pub condition: Option<String>,
}

/// Saved breakpoint definition. What an adapter made of it lives in
/// [`BreakpointBinding`], one per session.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct BreakpointRecord {
    pub id: String,
    pub kind: BreakpointKind,
    pub canonical_path: Option<String>,
    pub requested_line: Option<u32>,
    pub function_name: Option<String>,
    pub enabled: bool,
    pub condition: Option<String>,
    pub hit_count_operator: Option<HitCountOperator>,
    pub hit_count_value: Option<u32>,
    /// Why the definition cannot be sent to any adapter.
    pub validation_error: Option<String>,
}

/// How one debug session bound a breakpoint.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct BreakpointBinding {
    pub breakpoint_id: String,
    pub session_id: u64,
    pub state: BreakpointVerificationState,
    pub bound_line: Option<u32>,
    pub message: Option<String>,
    /// Source file a function breakpoint resolved to.
    pub source_path: Option<String>,
}

/// Payload for [`crate::events::Event::DebugBreakpointsUpdated`].
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct BreakpointUpdateEvent {
    pub workspace_path: String,
    /// Session whose bindings changed, if the update came from one.
    pub session_id: Option<u64>,
    pub breakpoints: Vec<BreakpointRecord>,
    /// Bindings of every live session. A breakpoint without an entry for a
    /// session is not bound in it.
    pub bindings: Vec<BreakpointBinding>,
    pub warning_message: Option<String>,
}

// ---------------------------------------------------------------------------
// Exception settings & inline helper (#121, #819)
// ---------------------------------------------------------------------------

/// Break behavior for an exception filter.
#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum ExceptionBreakMode {
    Never,
    UserUnhandled,
    Thrown,
}

/// One exception filter rule (built-in or custom).
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct ExceptionRule {
    pub exception_type: String,
    pub category: String,
    pub break_when_thrown: bool,
    pub break_on_user_unhandled: bool,
    pub is_custom: bool,
}

/// Result of adding a custom exception rule (#846). On failure the current
/// rules are still returned along with an error message.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct ExceptionRuleUpdateResult {
    pub rules: Vec<ExceptionRule>,
    pub error_message: Option<String>,
}

/// Adapter capability summary for exception filters.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct ExceptionCapabilities {
    /// False while no session exists or before the adapter has initialised;
    /// callers must not treat unknown as unsupported while this is false.
    #[uniffi(default = true)]
    pub is_known: bool,
    pub supports_thrown: bool,
    pub supports_user_unhandled: bool,
    pub supports_per_type_filters: bool,
    pub explanation: String,
}

/// One inner exception shown in the inline exception helper.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct InnerExceptionSummary {
    pub exception_type: String,
    pub message: String,
    pub stack_trace: Option<String>,
    pub variables_reference: u64,
}

/// Payload for [`crate::events::Event::DebugExceptionPaused`] (#819).
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct ExceptionHelperInfo {
    pub session_id: u64,
    pub stop_generation: u64,
    pub thread_id: i64,
    pub break_status: String,
    pub exception_type: String,
    pub message: String,
    pub failure_detail: Option<String>,
    pub source_file: Option<String>,
    pub source_line: Option<u32>,
    pub inner_exceptions: Vec<InnerExceptionSummary>,
    pub exception_variables_ref: u64,
    pub break_when_thrown_enabled: bool,
}

// ---------------------------------------------------------------------------
// Threads, Call Stack, Variables, Watch, DataTips, Debug Console
// (#123, #124, #125, #242, #823, #824)
// ---------------------------------------------------------------------------

/// One thread in the debuggee.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct DebugThreadInfo {
    pub id: i64,
    pub name: String,
    pub top_frame_location: Option<String>,
    pub is_active: bool,
}

/// One call stack frame.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct DebugStackFrame {
    pub stop_generation: u64,
    pub thread_id: i64,
    pub frame_id: i64,
    pub module_name: String,
    pub method_signature: String,
    pub source_file: Option<String>,
    pub source_line: Option<u32>,
    pub source_column: Option<u32>,
    pub is_external_code: bool,
    pub has_source: bool,
    #[uniffi(default = 0)]
    pub collapsed_frame_count: u32,
}

/// One variable row (locals, autos, watch, or evaluated expression).
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct DebugVariableNode {
    pub id: String,
    pub name: String,
    pub value: String,
    pub type_name: String,
    pub evaluate_name: Option<String>,
    pub variables_reference: u64,
    pub has_children: bool,
    pub changed: bool,
    pub error_message: Option<String>,
    pub can_set_value: bool,
}

/// Snapshot of locals and autos for the active frame.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct DebugVariablesSnapshot {
    pub session_id: u64,
    pub stop_generation: u64,
    pub frame_id: i64,
    pub locals: Vec<DebugVariableNode>,
    pub autos: Vec<DebugVariableNode>,
}

/// One watch expression with its latest evaluation state.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct DebugWatchEntry {
    pub id: String,
    pub expression: String,
    pub value: String,
    pub type_name: String,
    pub variables_reference: u64,
    pub has_children: bool,
    pub changed: bool,
    pub is_stale: bool,
    pub error_message: Option<String>,
}

/// Result of evaluating an expression in the active stack frame.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct DebugEvaluateResult {
    pub session_id: u64,
    pub stop_generation: u64,
    pub frame_id: i64,
    pub expression: String,
    pub value: String,
    pub type_name: String,
    pub variables_reference: u64,
    pub has_children: bool,
    pub error_message: Option<String>,
}

/// Pinned data tip attached to a source location (#823).
#[derive(Debug, Clone, PartialEq, uniffi::Record)]
pub struct PinnedDataTipRecord {
    pub id: String,
    pub canonical_path: String,
    pub line: u32,
    pub expression: String,
    pub note: String,
    pub offset_x: f64,
    pub offset_y: f64,
    pub collapsed: bool,
    pub value: String,
    pub type_name: String,
    pub variables_reference: u64,
    pub has_children: bool,
    pub changed: bool,
    pub is_available: bool,
    pub error_message: Option<String>,
}

/// Category of one Debug Console line (#824).
#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum DebugConsoleCategory {
    Stdout,
    Stderr,
    DebugWrite,
    Module,
    Pause,
    Exception,
    HotReload,
    ReplInput,
    ReplOutput,
    ReplError,
}

/// One Debug Console row carried in a batch (#824, #858).
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct DebugConsoleEntry {
    pub session_id: u64,
    pub seq: u64,
    pub timestamp_ms: u64,
    pub category: DebugConsoleCategory,
    pub message: String,
    pub variables_reference: u64,
    pub has_children: bool,
    pub type_name: Option<String>,
}

/// Payload for [`crate::events::Event::DebugConsoleBatchAppended`] (#858).
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct DebugConsoleBatchAppended {
    pub session_id: u64,
    pub entries: Vec<DebugConsoleEntry>,
    pub evicted_count: u64,
}

// ---------------------------------------------------------------------------
// Historical snapshots (#490)
// ---------------------------------------------------------------------------

/// Immutable snapshot captured at each debugger stop (#490).
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct DebugHistoricalSnapshot {
    pub snapshot_id: u64,
    pub session_id: u64,
    pub stop_generation: u64,
    pub timestamp_ms: u64,
    pub reason: DebugStopReason,
    pub source_file: Option<String>,
    pub source_line: Option<u32>,
    pub elapsed_ms: Option<u64>,
    pub active_thread_id: Option<i64>,
    pub frames: Vec<DebugStackFrame>,
    pub locals: Vec<DebugVariableNode>,
    pub autos: Vec<DebugVariableNode>,
}

/// Navigation state for the historical snapshot timeline (#490).
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct HistoricalNavigationState {
    pub active_snapshot_index: Option<u32>,
    pub total_snapshots: u32,
    pub evicted_count: u32,
    pub live_reverse_execution_supported: bool,
    pub live_reverse_explanation: String,
}

/// Payload for [`crate::events::Event::DebugSessionEvicted`]: the backend has
/// released everything it kept for this ended session.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct DebugSessionEvicted {
    pub session_id: u64,
}

/// Payload for [`crate::events::Event::DebugHistoricalSnapshotRecorded`] (#850).
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct DebugHistoricalSnapshotRecorded {
    pub session_id: u64,
    pub snapshot_id: u64,
    pub timeline_event_id: u64,
    pub navigation_state: HistoricalNavigationState,
}

// ---------------------------------------------------------------------------
// Diagnostic Tools (#248, #250, #251, #252)
// ---------------------------------------------------------------------------

/// Category of one Diagnostic Tools timeline event.
#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum DiagnosticEventCategory {
    Breakpoint,
    Step,
    Exception,
    Output,
    Lifecycle,
    GarbageCollection,
    MemorySnapshot,
    HotReload,
}

/// One event on the Diagnostic Tools timeline.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct DiagnosticTimelineEvent {
    pub id: u64,
    pub session_id: u64,
    pub timestamp_ms: u64,
    pub relative_ms: u64,
    pub elapsed_ms: Option<u64>,
    pub category: DiagnosticEventCategory,
    pub title: String,
    pub detail: String,
    pub source_file: Option<String>,
    pub source_line: Option<u32>,
    pub snapshot_id: Option<u64>,
    /// Memory snapshot this event reports; set only for a completed capture.
    /// `snapshot_id` is the historical (stop) snapshot and is unrelated.
    #[uniffi(default = None)]
    pub memory_snapshot_id: Option<u64>,
    /// Stop that wrote this event; `None` for events that are not a stop.
    #[uniffi(default = None)]
    pub stop_generation: Option<u64>,
    /// Thread that was active at the stop; `None` for events that are not a stop.
    #[uniffi(default = None)]
    pub thread_id: Option<i64>,
}

/// Payload for [`crate::events::Event::DebugTimelineBatchAppended`] (#858).
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct DebugTimelineBatchAppended {
    pub session_id: u64,
    pub entries: Vec<DiagnosticTimelineEvent>,
    pub evicted_count: u64,
    /// The output events included in `evicted_count`.
    #[uniffi(default = 0)]
    pub output_evicted_count: u64,
}

/// Eviction metadata for one session's retained Diagnostic Tools timeline.
#[derive(Debug, Clone, PartialEq, Eq, Default, uniffi::Record)]
pub struct DebugTimelineEvictionInfo {
    pub evicted_count: u64,
    pub retained_from_ms: Option<u64>,
    #[uniffi(default = None)]
    pub output_retained_from_ms: Option<u64>,
    /// The output events included in `evicted_count`.
    #[uniffi(default = 0)]
    pub output_evicted_count: u64,
}

/// One Diagnostic Tools telemetry sample.
///
/// Memory is stored in exact bytes and CPU in hundredths of a percent
/// (`1250` = 12.50%) so the event payload remains integer-exact and `Eq`.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct DiagnosticTelemetrySample {
    pub session_id: u64,
    pub timestamp_ms: u64,
    pub relative_ms: u64,
    pub process_memory_bytes: u64,
    pub gc_heap_bytes: u64,
    pub cpu_percent_hundredths: u32,
    pub is_gap: bool,
    pub gc_generation: Option<u32>,
}

/// Identity retained from EventPipe method/module metadata for resolving a
/// CPU profile frame to its verified source definition (#833).
#[derive(Debug, Clone, PartialEq, Eq, Hash, uniffi::Record)]
pub struct CpuFrameSourceIdentity {
    pub module_id: u64,
    pub method_token: u32,
    pub method_signature: String,
    pub module_load_generation: u64,
}

/// Explicit reason a CPU frame could not be resolved to a source location.
#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum CpuFrameSourceUnavailableReason {
    ExternalCode,
    UnresolvedFrame,
    MissingIdentity,
    SessionUnavailable,
    ModuleUnavailable,
    ModuleReloaded,
    ModuleIdentityMismatch,
    PdbUnavailable,
    PdbMismatch,
    MethodUnavailable,
    AmbiguousSource,
    SourceFileUnavailable,
}

/// Verified source definition for one CPU profile frame.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct CpuFrameSourceLocation {
    pub file_path: String,
    pub line: u32,
    pub column: Option<u32>,
    pub module_mvid: String,
    pub is_async_state_machine: bool,
}

/// Result of resolving one CPU profile frame source off the UI thread.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct CpuFrameSourceResolution {
    pub session_id: u64,
    pub resolved: bool,
    pub location: Option<CpuFrameSourceLocation>,
    pub unavailable_reason: Option<CpuFrameSourceUnavailableReason>,
    pub message: String,
}

/// One node in the CPU profiler call tree.
#[derive(Debug, Clone, PartialEq, uniffi::Record)]
pub struct CpuProfileNode {
    pub id: String,
    pub function_name: String,
    pub module_name: String,
    pub total_cpu_ms: f64,
    pub total_cpu_percent: f64,
    pub self_cpu_ms: f64,
    pub self_cpu_percent: f64,
    pub is_external_code: bool,
    pub is_unresolved: bool,
    pub source_file: Option<String>,
    pub source_line: Option<u32>,
    pub source_identity: Option<CpuFrameSourceIdentity>,
    pub children: Vec<CpuProfileNode>,
}

/// Result of a CPU profiling session range.
#[derive(Debug, Clone, PartialEq, uniffi::Record)]
pub struct CpuProfileSnapshot {
    pub session_id: u64,
    pub is_recording: bool,
    pub range_start_ms: u64,
    pub range_end_ms: u64,
    pub total_samples: u64,
    pub hot_paths: Vec<CpuProfileNode>,
    pub call_tree: Vec<CpuProfileNode>,
    /// Samples held for the session regardless of the range, so that an empty
    /// interval can be told apart from no data (#879).
    #[uniffi(default = 0)]
    pub session_sample_count: u64,
}

/// One row in the memory snapshot comparison table.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct MemoryHeapTypeRow {
    pub type_name: String,
    pub count: u64,
    pub shallow_size_bytes: u64,
    pub inclusive_size_bytes: u64,
    /// The traversal limit was reached, so the inclusive size is a lower bound.
    #[uniffi(default = false)]
    pub inclusive_is_partial: bool,
    pub count_diff: i64,
    pub size_diff: i64,
    pub is_new_type: bool,
    pub is_system_type: bool,
    pub paths_to_root: Vec<String>,
}

/// Summary of one captured memory snapshot.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct MemorySnapshotSummary {
    pub snapshot_id: u64,
    pub session_id: u64,
    pub timestamp_ms: u64,
    pub relative_ms: u64,
    pub total_objects: u64,
    pub total_heap_bytes: u64,
    pub objects_diff: i64,
    pub heap_bytes_diff: i64,
    pub status: String,
    pub error_message: Option<String>,
    /// Older snapshot removed to keep the session's cap; set only on the
    /// summary returned by the capture that removed it.
    #[uniffi(default = None)]
    pub removed_snapshot_id: Option<u64>,
}

/// Comparison between a memory snapshot and an optional baseline snapshot.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct MemorySnapshotComparison {
    pub session_id: u64,
    pub snapshot_id: u64,
    pub baseline_snapshot_id: Option<u64>,
    pub rows: Vec<MemoryHeapTypeRow>,
    pub error_message: Option<String>,
}

// ---------------------------------------------------------------------------
// Hot Reload (#259)
// ---------------------------------------------------------------------------

/// One structured rude edit reported by Hot Reload.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct HotReloadRudeEdit {
    pub code: String,
    pub message: String,
    pub file_path: Option<String>,
    pub line: Option<u32>,
}

/// Outcome classification for one Hot Reload attempt (#836).
#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum HotReloadApplyOutcome {
    Applied,
    NoChanges,
    Rejected,
    RunningRequired,
    Uncertain,
    /// Some modules were updated and others were not; updates cannot roll back.
    PartiallyApplied,
}

/// What happened to one modified module in a Hot Reload batch (#837).
#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum HotReloadModuleStatus {
    Acknowledged,
    Failed,
    Unknown,
    Unattempted,
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct HotReloadModuleResult {
    pub assembly_name: String,
    pub status: HotReloadModuleStatus,
    pub reason: Option<String>,
}

/// Payload for [`crate::events::Event::DebugHotReloadUpdated`] (#259).
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct HotReloadApplyResult {
    pub session_id: u64,
    pub applied: bool,
    pub applied_file_count: u32,
    pub outcome: HotReloadApplyOutcome,
    pub summary: String,
    pub rude_edits: Vec<HotReloadRudeEdit>,
    pub requires_rebuild_and_restart: bool,
    pub error_message: Option<String>,
    #[uniffi(default = 0)]
    pub batch_id: u64,
    /// One entry per modified module; empty when none got as far as validation.
    #[uniffi(default = [])]
    pub modules: Vec<HotReloadModuleResult>,
}
