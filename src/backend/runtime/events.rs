use std::collections::HashMap;
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::{Arc, LazyLock, Mutex};

use crate::debug::{
    BreakpointUpdateEvent, DebugConsoleBatchAppended, DebugHistoricalSnapshotRecorded,
    DebugSessionEvicted, DebugSessionSnapshot, DebugTimelineBatchAppended,
    DebugWebLaunchSnapshot, DiagnosticTelemetrySample, ExceptionHelperInfo,
    HotReloadApplyResult,
};
use crate::dotnet::diagnostics::ParsedBuildDiagnostic;
use crate::dotnet::transcript::OutputStreamKind;
pub use crate::nuget::metadata::{
    NugetDependencyGroup, NugetPackageDependency, NugetPackageMetadata,
};
use crate::testing::{TestCaseResult, TestDiscoverySnapshot, TestRunSnapshot};

/// Payload for [`Event::WorkspaceOpened`].
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct WorkspaceOpened {
    pub path: String,
}

/// Payload for [`Event::GitBranchChanged`].
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct GitBranchChanged {
    pub repo_path: String,
    pub branch: String,
}

/// Payload for [`Event::GitCommitCreated`].
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct GitCommitCreated {
    pub repo_path: String,
    pub oid: String,
    pub summary: String,
}

/// Lifecycle state of a language server.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Enum)]
pub enum LspServerState {
    Stopped,
    Starting,
    Running,
    Failed { reason: String },
}

/// Payload for [`Event::LspServerStateChanged`].
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct LspServerStateChanged {
    pub language: String,
    pub state: LspServerState,
}

/// Payload for [`Event::LspDiagnosticsUpdated`].
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct LspDiagnosticsUpdated {
    pub language: String,
    pub uri: String,
    pub error_count: u32,
    pub warning_count: u32,
}

/// Payload for [`Event::PluginEvent`].
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct PluginEvent {
    pub plugin_id: String,
    pub name: String,
    pub payload: String,
}

/// Escape hatch for dynamic / custom events not yet modelled as a variant.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct CustomEvent {
    pub name: String,
    pub payload: String,
}

/// Kind of .NET operation tracked by the runner.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Enum)]
pub enum DotnetOperationKind {
    Restore,
    Build,
    Run,
}

/// Lifecycle state of a .NET operation.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Enum)]
pub enum DotnetOperationState {
    Running,
    Succeeded,
    Failed,
    Cancelled,
    Exited,
    Stopped,
    LaunchFailed,
}

/// Immutable snapshot of a .NET restore, build, or run operation.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct DotnetOperationSnapshot {
    pub workspace_path: String,
    pub operation_id: u64,
    pub kind: DotnetOperationKind,
    pub state: DotnetOperationState,
    pub captured_target_name: String,
    pub captured_target_path: String,
    pub captured_configuration: Option<String>,
    pub captured_framework: Option<String>,
    pub captured_profile_name: Option<String>,
    pub session_tag: Option<String>,
    pub pid: Option<u32>,
    pub exit_code: Option<i32>,
    pub elapsed_ms: u64,
    pub error_count: u32,
    pub warning_count: u32,
    pub summary_message: String,
}

/// A transcript line appended to one operation's output.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct DotnetOutputAppended {
    pub workspace_path: String,
    pub operation_id: u64,
    pub seq: u64,
    pub stream: OutputStreamKind,
    pub line: String,
    pub is_truncated: bool,
    pub omitted_lines: u64,
    pub truncation_notice: Option<String>,
}

/// Structured build problems parsed from one build operation.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct DotnetBuildProblemsUpdated {
    pub workspace_path: String,
    pub operation_id: u64,
    pub target_path: String,
    pub target_display: String,
    pub framework: Option<String>,
    pub is_final: bool,
    pub cleared_previous_count: u32,
    pub diagnostics: Vec<ParsedBuildDiagnostic>,
}

/// Outcome of a single-source NuGet package search (#102).
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Enum)]
pub enum NugetSearchOutcome {
    Searching,
    Results,
    Empty,
    AuthFailed,
    Cancelled,
    SourceUnavailable,
    Error,
}

/// Package metadata returned by a single-source NuGet search.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct NugetSearchPackage {
    pub package_id: String,
    pub authors: String,
    pub description: String,
    pub latest_version: String,
    pub available_versions: Vec<String>,
    pub source_key: String,
    pub project_url: Option<String>,
    pub license_expression: Option<String>,
    pub repository_url: Option<String>,
    pub total_downloads: Option<u64>,
    pub owners: String,
    pub icon_url: Option<String>,
    pub license_url: Option<String>,
    pub tags: Vec<String>,
    pub verified: bool,
}

/// Payload for [`Event::NugetSearchUpdated`].
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct NugetSearchEvent {
    pub workspace_path: String,
    pub request_id: u64,
    pub source_key: String,
    pub query: String,
    pub outcome: NugetSearchOutcome,
    pub packages: Vec<NugetSearchPackage>,
    pub total_hits: u64,
    pub sanitized_url: Option<String>,
    pub message: Option<String>,
}

/// Availability status of a direct NuGet package reference (#104).
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Enum)]
pub enum NugetUpdateStatus {
    UpdateAvailable,
    UpToDate,
    Unknown,
}

/// One direct package checked against configured feeds.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct NugetPackageUpdateItem {
    pub package_id: String,
    pub project_path: String,
    pub project_name: String,
    pub installed_version: Option<String>,
    pub latest_version: Option<String>,
    pub status: NugetUpdateStatus,
    pub status_detail: String,
    pub source_key: Option<String>,
    pub is_prerelease: bool,
}

/// Per-feed failure reported by an update check.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct NugetFeedCheckFailure {
    pub source_key: String,
    pub sanitized_url: String,
    pub message: String,
}

/// Payload for [`Event::NugetPackageDetailsLoaded`].
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct NugetPackageDetailsEvent {
    pub workspace_path: String,
    pub request_id: u64,
    pub source_key: String,
    pub package_id: String,
    pub version: String,
    pub metadata: Option<NugetPackageMetadata>,
    pub error: Option<String>,
}

/// Lifecycle state of a manual update check.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Enum)]
pub enum NugetUpdateCheckState {
    Running,
    Completed,
    Incomplete,
    Cancelled,
    Failed,
}

/// Payload for [`Event::NugetUpdateCheckUpdated`].
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct NugetUpdateCheckEvent {
    pub workspace_path: String,
    pub request_id: u64,
    pub project_path: String,
    pub include_prerelease: bool,
    pub state: NugetUpdateCheckState,
    pub checked_feed_count: u32,
    pub confirmed_feed_names: Vec<String>,
    pub items: Vec<NugetPackageUpdateItem>,
    pub failed_feeds: Vec<NugetFeedCheckFailure>,
    pub message: Option<String>,
}

/// Kind of NuGet project mutation (#103, #105, #106).
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Enum)]
pub enum NugetMutationKind {
    Install,
    Update,
    Remove,
}

/// Lifecycle state of a NuGet project mutation.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Enum)]
pub enum NugetMutationState {
    Running,
    Succeeded,
    Failed,
    Cancelled,
}

/// Step of a NuGet project mutation.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Enum)]
pub enum NugetMutationStep {
    ReadConfig,
    WriteFile,
    RestoreVerify,
    Done,
}

/// Payload for [`Event::NugetMutationUpdated`].
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct NugetMutationEvent {
    pub workspace_path: String,
    pub operation_id: u64,
    pub kind: NugetMutationKind,
    pub state: NugetMutationState,
    pub step: NugetMutationStep,
    pub package_id: String,
    pub project_path: String,
    pub project_name: String,
    pub source_key: Option<String>,
    pub prior_version: Option<String>,
    pub target_version: Option<String>,
    pub declaration_file_name: Option<String>,
    pub file_modified: bool,
    pub verified: bool,
    pub remained_transitive: bool,
    pub remaining_transitive_required_by: Option<String>,
    pub remaining_transitive_chain: Vec<String>,
    pub summary: String,
    pub detail: Option<String>,
}

impl CustomEvent {
    pub fn new(name: impl Into<String>, payload: impl Into<String>) -> Self {
        Self {
            name: name.into(),
            payload: payload.into(),
        }
    }
}

/// Typed event envelope transported across the Rust/Swift boundary.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Enum)]
pub enum Event {
    WorkspaceOpened(WorkspaceOpened),
    GitBranchChanged(GitBranchChanged),
    GitCommitCreated(GitCommitCreated),
    LspServerStateChanged(LspServerStateChanged),
    LspDiagnosticsUpdated(LspDiagnosticsUpdated),
    PluginEvent(PluginEvent),
    Custom(CustomEvent),
    DotnetOperationChanged(DotnetOperationSnapshot),
    DotnetOutputAppended(DotnetOutputAppended),
    DotnetBuildProblemsUpdated(DotnetBuildProblemsUpdated),
    NugetSearchUpdated(NugetSearchEvent),
    NugetUpdateCheckUpdated(NugetUpdateCheckEvent),
    NugetMutationUpdated(NugetMutationEvent),
    NugetPackageDetailsLoaded(NugetPackageDetailsEvent),
    TestDiscoveryUpdated(TestDiscoverySnapshot),
    TestRunUpdated(TestRunSnapshot),
    TestCaseUpdated(TestCaseResult),
    DebugSessionUpdated(DebugSessionSnapshot),
    DebugBreakpointsUpdated(BreakpointUpdateEvent),
    DebugConsoleBatchAppended(DebugConsoleBatchAppended),
    DebugExceptionPaused(ExceptionHelperInfo),
    DebugTimelineBatchAppended(DebugTimelineBatchAppended),
    DebugHistoricalSnapshotRecorded(DebugHistoricalSnapshotRecorded),
    DebugSessionEvicted(DebugSessionEvicted),
    DebugTelemetrySampled(DiagnosticTelemetrySample),
    DebugHotReloadUpdated(HotReloadApplyResult),
    DebugWebLaunchUpdated(DebugWebLaunchSnapshot),
}

/// Converts a typed payload into an [`Event`] for dispatching.
pub trait IntoEvent {
    fn into_event(self) -> Event;
}

impl IntoEvent for Event {
    fn into_event(self) -> Event {
        self
    }
}

impl IntoEvent for WorkspaceOpened {
    fn into_event(self) -> Event {
        Event::WorkspaceOpened(self)
    }
}

impl IntoEvent for GitBranchChanged {
    fn into_event(self) -> Event {
        Event::GitBranchChanged(self)
    }
}

impl IntoEvent for GitCommitCreated {
    fn into_event(self) -> Event {
        Event::GitCommitCreated(self)
    }
}

impl IntoEvent for LspServerStateChanged {
    fn into_event(self) -> Event {
        Event::LspServerStateChanged(self)
    }
}

impl IntoEvent for LspDiagnosticsUpdated {
    fn into_event(self) -> Event {
        Event::LspDiagnosticsUpdated(self)
    }
}

impl IntoEvent for PluginEvent {
    fn into_event(self) -> Event {
        Event::PluginEvent(self)
    }
}

impl IntoEvent for CustomEvent {
    fn into_event(self) -> Event {
        Event::Custom(self)
    }
}

impl IntoEvent for DotnetOperationSnapshot {
    fn into_event(self) -> Event {
        Event::DotnetOperationChanged(self)
    }
}

impl IntoEvent for DotnetOutputAppended {
    fn into_event(self) -> Event {
        Event::DotnetOutputAppended(self)
    }
}

impl IntoEvent for DotnetBuildProblemsUpdated {
    fn into_event(self) -> Event {
        Event::DotnetBuildProblemsUpdated(self)
    }
}

impl IntoEvent for NugetSearchEvent {
    fn into_event(self) -> Event {
        Event::NugetSearchUpdated(self)
    }
}

impl IntoEvent for NugetUpdateCheckEvent {
    fn into_event(self) -> Event {
        Event::NugetUpdateCheckUpdated(self)
    }
}

impl IntoEvent for NugetMutationEvent {
    fn into_event(self) -> Event {
        Event::NugetMutationUpdated(self)
    }
}

impl IntoEvent for NugetPackageDetailsEvent {
    fn into_event(self) -> Event {
        Event::NugetPackageDetailsLoaded(self)
    }
}

impl IntoEvent for TestDiscoverySnapshot {
    fn into_event(self) -> Event {
        Event::TestDiscoveryUpdated(self)
    }
}

impl IntoEvent for TestRunSnapshot {
    fn into_event(self) -> Event {
        Event::TestRunUpdated(self)
    }
}

impl IntoEvent for TestCaseResult {
    fn into_event(self) -> Event {
        Event::TestCaseUpdated(self)
    }
}

impl IntoEvent for DebugSessionSnapshot {
    fn into_event(self) -> Event {
        Event::DebugSessionUpdated(self)
    }
}

impl IntoEvent for BreakpointUpdateEvent {
    fn into_event(self) -> Event {
        Event::DebugBreakpointsUpdated(self)
    }
}

impl IntoEvent for DebugConsoleBatchAppended {
    fn into_event(self) -> Event {
        Event::DebugConsoleBatchAppended(self)
    }
}

impl IntoEvent for ExceptionHelperInfo {
    fn into_event(self) -> Event {
        Event::DebugExceptionPaused(self)
    }
}

impl IntoEvent for DebugTimelineBatchAppended {
    fn into_event(self) -> Event {
        Event::DebugTimelineBatchAppended(self)
    }
}

impl IntoEvent for DebugHistoricalSnapshotRecorded {
    fn into_event(self) -> Event {
        Event::DebugHistoricalSnapshotRecorded(self)
    }
}

impl IntoEvent for DebugSessionEvicted {
    fn into_event(self) -> Event {
        Event::DebugSessionEvicted(self)
    }
}

impl IntoEvent for DiagnosticTelemetrySample {
    fn into_event(self) -> Event {
        Event::DebugTelemetrySampled(self)
    }
}

impl IntoEvent for HotReloadApplyResult {
    fn into_event(self) -> Event {
        Event::DebugHotReloadUpdated(self)
    }
}

impl IntoEvent for DebugWebLaunchSnapshot {
    fn into_event(self) -> Event {
        Event::DebugWebLaunchUpdated(self)
    }
}

/// Listener callback used by the Rust-side event bus.
pub type EventCallback = Arc<dyn Fn(&Event) + Send + Sync>;

/// Thread-safe in-process pub/sub bus.
#[derive(Default)]
pub struct EventBus {
    next_id: AtomicU64,
    listeners: Mutex<HashMap<u64, EventCallback>>,
}

impl EventBus {
    pub fn new() -> Self {
        Self::default()
    }

    /// Registers a listener and returns its subscription id.
    pub fn subscribe(&self, listener: EventCallback) -> u64 {
        let id = self.next_id.fetch_add(1, Ordering::Relaxed) + 1;
        self.listeners
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
            .insert(id, listener);
        id
    }

    /// Removes a listener; returns `true` if the subscription existed.
    pub fn unsubscribe(&self, subscription_id: u64) -> bool {
        self.listeners
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
            .remove(&subscription_id)
            .is_some()
    }

    /// Dispatches a typed event (or an [`Event`] value) to all current
    /// listeners and returns how many were notified. Listeners are snapshotted
    /// before invocation, so a listener may subscribe/unsubscribe/dispatch
    /// without deadlocking.
    pub fn dispatch(&self, event: impl IntoEvent) -> usize {
        let event = event.into_event();
        crate::debug::output::flush_before_control_event(&event);
        let listeners: Vec<EventCallback> = {
            let listeners = self
                .listeners
                .lock()
                .unwrap_or_else(|poisoned| poisoned.into_inner());
            listeners.values().cloned().collect()
        };
        for listener in &listeners {
            listener(&event);
        }
        listeners.len()
    }

    pub fn listener_count(&self) -> usize {
        self.listeners
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
            .len()
    }
}

static EVENT_BUS: LazyLock<EventBus> = LazyLock::new(EventBus::new);

/// Subscribes a Rust listener to the global event bus.
pub fn subscribe(listener: impl Fn(&Event) + Send + Sync + 'static) -> u64 {
    EVENT_BUS.subscribe(Arc::new(listener))
}

/// Removes a listener from the global event bus.
pub fn unsubscribe(subscription_id: u64) -> bool {
    EVENT_BUS.unsubscribe(subscription_id)
}

/// Dispatches a typed event on the global event bus and returns the listener count.
pub fn dispatch(event: impl IntoEvent) -> usize {
    EVENT_BUS.dispatch(event)
}

/// Spawns a background thread that dispatches `event` after `delay`.
pub fn schedule_delayed(delay: std::time::Duration, event: impl IntoEvent + Send + 'static) {
    let event = event.into_event();
    std::thread::spawn(move || {
        std::thread::sleep(delay);
        dispatch(event);
    });
}

/// Number of listeners currently registered on the global event bus.
pub fn listener_count() -> usize {
    EVENT_BUS.listener_count()
}
