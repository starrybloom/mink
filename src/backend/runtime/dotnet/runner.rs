//! Restore, build, and non-debug run process lifecycle management (#95, #96, #97, #98, #99).

use std::collections::{BTreeMap, HashMap, HashSet};
use std::fs;
use std::io::{self, Read};
use std::path::{Path, PathBuf};
use std::process::{Child, Command, Stdio};
use std::sync::atomic::{AtomicU32, Ordering};
use std::sync::{Arc, Condvar, Mutex};
use std::thread::{self, JoinHandle, ThreadId};
use std::time::{Duration, Instant, SystemTime, UNIX_EPOCH};

use crate::capability::{INSTALL, dotnet};
use crate::dotnet::diagnostics::{
    BuildDiagnosticRegistry, ParsedBuildDiagnostic, parse_build_diagnostic_line,
};
use crate::dotnet::profiles::{
    LaunchProfileValidationError, ResolvedLaunchProfile, resolve_launch_profile,
};
use crate::dotnet::targets::{self, DotnetConfiguration, DotnetTargetKind};
use crate::dotnet::transcript::{
    LineAssembler, OperationTranscriptSnapshot, OutputStreamKind, TranscriptLine, TranscriptStore,
};
use crate::events::{
    self, DotnetBuildProblemsUpdated, DotnetOperationKind, DotnetOperationSnapshot,
    DotnetOperationState, DotnetOutputAppended, Event,
};
use crate::tools::{Inner, WorkspaceTools, lock};

const READ_CHUNK_BYTES: usize = 4096;
const GROUP_GONE_TIMEOUT: Duration = Duration::from_millis(300);
const STOP_GRACE_TIMEOUT: Duration = Duration::from_millis(250);

#[cfg(unix)]
const SIGKILL: i32 = libc::SIGKILL;
#[cfg(not(unix))]
const SIGKILL: i32 = 9;
#[cfg(unix)]
const SIGTERM: i32 = libc::SIGTERM;
#[cfg(not(unix))]
const SIGTERM: i32 = 15;

static SESSION_COUNTER: AtomicU32 = AtomicU32::new(1);

/// Request to run `dotnet restore` for a chosen target.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct DotnetRestoreRequest {
    pub target_path: String,
    pub target_name: String,
    pub framework: Option<String>,
}

/// Request to run `dotnet build` for a captured target selection.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct DotnetBuildRequest {
    pub target_path: String,
    pub target_name: String,
    pub target_kind: DotnetTargetKind,
    pub configuration: DotnetConfiguration,
    pub framework: Option<String>,
}

/// Request to start a non-debug run session for a project.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct DotnetRunRequest {
    pub project_path: String,
    pub configuration: DotnetConfiguration,
    pub framework: Option<String>,
    pub profile_name: Option<String>,
}

/// Result of requesting a restore, build, or run start.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct DotnetOperationStartResult {
    pub started: bool,
    /// `0` when rejected before a session existed; non-zero when a transcript
    /// was created, including launch failures.
    pub operation_id: u64,
    pub snapshot: Option<DotnetOperationSnapshot>,
    pub rejection_reason: Option<String>,
    pub profile_error: Option<LaunchProfileValidationError>,
}

pub(crate) struct DotnetState {
    pub(crate) operations: BTreeMap<u64, Arc<DotnetOperation>>,
    pub(crate) transcripts: Arc<Mutex<TranscriptStore>>,
    pub(crate) diagnostics: Arc<Mutex<BuildDiagnosticRegistry>>,
}

impl DotnetState {
    pub(crate) fn new() -> Self {
        Self {
            operations: BTreeMap::new(),
            transcripts: Arc::new(Mutex::new(TranscriptStore::new())),
            diagnostics: Arc::new(Mutex::new(BuildDiagnosticRegistry::new())),
        }
    }
}

#[derive(Clone)]
struct OperationSpec {
    kind: DotnetOperationKind,
    captured_target_name: String,
    captured_target_path: String,
    captured_configuration: Option<String>,
    captured_framework: Option<String>,
    captured_profile_name: Option<String>,
    session_tag: Option<String>,
    target_display: String,
    default_project_path: Option<PathBuf>,
    initial_summary: String,
}

struct OperationRuntime {
    state: DotnetOperationState,
    pid: Option<u32>,
    exit_code: Option<i32>,
    elapsed_ms: u64,
    summary_message: String,
    error_count: u32,
    warning_count: u32,
    diagnostics: Vec<ParsedBuildDiagnostic>,
    seen_diagnostics: HashSet<String>,
}

pub(crate) struct DotnetOperation {
    id: u64,
    workspace_path: String,
    workspace_root: PathBuf,
    kind: DotnetOperationKind,
    captured_target_name: String,
    captured_target_path: String,
    captured_configuration: Option<String>,
    captured_framework: Option<String>,
    captured_profile_name: Option<String>,
    session_tag: Option<String>,
    target_display: String,
    default_project_path: Option<PathBuf>,
    transcripts: Arc<Mutex<TranscriptStore>>,
    diagnostics_registry: Arc<Mutex<BuildDiagnosticRegistry>>,
    emission: DotnetEmission,
    output_order: Mutex<()>,
    runtime: Mutex<OperationRuntime>,
    started_at: Instant,
    pgid: i32,
}

impl DotnetOperation {
    #[allow(clippy::too_many_arguments)]
    fn new(
        id: u64,
        workspace_root: &Path,
        workspace_path: String,
        spec: OperationSpec,
        transcripts: Arc<Mutex<TranscriptStore>>,
        diagnostics_registry: Arc<Mutex<BuildDiagnosticRegistry>>,
        pgid: i32,
        pid: Option<u32>,
    ) -> Self {
        Self {
            id,
            workspace_path,
            workspace_root: workspace_root.to_path_buf(),
            kind: spec.kind,
            captured_target_name: spec.captured_target_name,
            captured_target_path: spec.captured_target_path,
            captured_configuration: spec.captured_configuration,
            captured_framework: spec.captured_framework,
            captured_profile_name: spec.captured_profile_name,
            session_tag: spec.session_tag,
            target_display: spec.target_display,
            default_project_path: spec.default_project_path,
            transcripts,
            diagnostics_registry,
            emission: DotnetEmission::new(),
            output_order: Mutex::new(()),
            runtime: Mutex::new(OperationRuntime {
                state: DotnetOperationState::Running,
                pid,
                exit_code: None,
                elapsed_ms: 0,
                summary_message: spec.initial_summary,
                error_count: 0,
                warning_count: 0,
                diagnostics: Vec::new(),
                seen_diagnostics: HashSet::new(),
            }),
            started_at: Instant::now(),
            pgid,
        }
    }

    fn snapshot(&self) -> DotnetOperationSnapshot {
        let runtime = lock(&self.runtime);
        let elapsed_ms = if runtime.state == DotnetOperationState::Running {
            self.started_at.elapsed().as_millis() as u64
        } else {
            runtime.elapsed_ms
        };
        DotnetOperationSnapshot {
            workspace_path: self.workspace_path.clone(),
            operation_id: self.id,
            kind: self.kind.clone(),
            state: runtime.state.clone(),
            captured_target_name: self.captured_target_name.clone(),
            captured_target_path: self.captured_target_path.clone(),
            captured_configuration: self.captured_configuration.clone(),
            captured_framework: self.captured_framework.clone(),
            captured_profile_name: self.captured_profile_name.clone(),
            session_tag: self.session_tag.clone(),
            pid: runtime.pid,
            exit_code: runtime.exit_code,
            elapsed_ms,
            error_count: runtime.error_count,
            warning_count: runtime.warning_count,
            summary_message: runtime.summary_message.clone(),
        }
    }

    fn append_output(&self, stream: OutputStreamKind, text: String) -> Option<TranscriptLine> {
        // Serialize line sequencing with event delivery across stdout/stderr threads.
        let _order = lock(&self.output_order);
        let mut appended = None;
        self.emission.run_nonterminal(|| {
            appended = self.append_output_unchecked(stream, text);
        });
        appended
    }

    fn append_output_unchecked(
        &self,
        stream: OutputStreamKind,
        text: String,
    ) -> Option<TranscriptLine> {
        let update = {
            let mut store = lock(&self.transcripts);
            store.append_line(self.id, stream, text)
        };
        let (line, is_truncated, omitted_lines, truncation_notice) = update?;
        events::dispatch(Event::DotnetOutputAppended(DotnetOutputAppended {
            workspace_path: self.workspace_path.clone(),
            operation_id: self.id,
            seq: line.seq,
            stream: line.stream,
            line: line.text.clone(),
            is_truncated,
            omitted_lines,
            truncation_notice,
        }));
        Some(line)
    }

    fn handle_line(&self, stream: OutputStreamKind, text: String) {
        if self.append_output(stream, text.clone()).is_none() {
            return;
        }
        match self.kind {
            DotnetOperationKind::Build => self.handle_build_diagnostic(&text),
            DotnetOperationKind::Restore => self.handle_restore_diagnostic(&text),
            DotnetOperationKind::Run => {}
        }
    }

    fn handle_build_diagnostic(&self, line: &str) {
        let Some(diagnostic) = parse_build_diagnostic_line(
            line,
            &self.workspace_root,
            self.default_project_path.as_deref(),
            self.captured_framework.as_deref(),
        ) else {
            return;
        };
        let current_diagnostics = {
            let mut runtime = lock(&self.runtime);
            if self.emission.is_claimed() {
                return;
            }
            if !runtime.seen_diagnostics.insert(diagnostic.id.clone()) {
                return;
            }
            match diagnostic.severity.as_str() {
                "error" => runtime.error_count = runtime.error_count.saturating_add(1),
                "warning" => runtime.warning_count = runtime.warning_count.saturating_add(1),
                _ => {}
            }
            runtime.diagnostics.push(diagnostic);
            runtime.diagnostics.clone()
        };
        let update = DotnetBuildProblemsUpdated {
            workspace_path: self.workspace_path.clone(),
            operation_id: self.id,
            target_path: self.captured_target_path.clone(),
            target_display: self.target_display.clone(),
            framework: self.captured_framework.clone(),
            is_final: false,
            cleared_previous_count: 0,
            diagnostics: current_diagnostics,
        };
        self.emission.run_nonterminal(|| {
            events::dispatch(Event::DotnetBuildProblemsUpdated(update));
        });
    }

    fn handle_restore_diagnostic(&self, line: &str) {
        let Some(diagnostic) = parse_build_diagnostic_line(
            line,
            &self.workspace_root,
            self.default_project_path.as_deref(),
            self.captured_framework.as_deref(),
        ) else {
            return;
        };
        let mut runtime = lock(&self.runtime);
        if self.emission.is_claimed() {
            return;
        }
        if !runtime.seen_diagnostics.insert(diagnostic.id.clone()) {
            return;
        }
        match diagnostic.severity.as_str() {
            "error" => runtime.error_count = runtime.error_count.saturating_add(1),
            "warning" => runtime.warning_count = runtime.warning_count.saturating_add(1),
            _ => {}
        }
        runtime.diagnostics.push(diagnostic);
    }

    fn emit_running(&self) {
        let snapshot = self.snapshot();
        self.emission.run_nonterminal(|| {
            events::dispatch(Event::DotnetOperationChanged(snapshot));
        });
    }

    fn counts(&self) -> (u32, u32) {
        let runtime = lock(&self.runtime);
        (runtime.error_count, runtime.warning_count)
    }

    fn build_final_update(&self) -> DotnetBuildProblemsUpdated {
        let diagnostics = {
            let runtime = lock(&self.runtime);
            runtime.diagnostics.clone()
        };
        let update = {
            let mut registry = lock(&self.diagnostics_registry);
            registry.replace_target_diagnostics(
                &self.captured_target_path,
                &self.target_display,
                self.captured_framework.as_deref(),
                diagnostics,
            )
        };
        DotnetBuildProblemsUpdated {
            workspace_path: self.workspace_path.clone(),
            operation_id: self.id,
            target_path: self.captured_target_path.clone(),
            target_display: update.target_display,
            framework: update.framework,
            is_final: true,
            cleared_previous_count: update.cleared_previous_count,
            diagnostics: update.diagnostics,
        }
    }

    pub(crate) fn claim_terminal(&self) -> bool {
        self.emission.claim()
    }

    pub(crate) fn action_name(&self) -> &'static str {
        match self.kind {
            DotnetOperationKind::Restore => "restore",
            DotnetOperationKind::Build => "build",
            DotnetOperationKind::Run => "run",
        }
    }

    pub(crate) fn terminate_now(&self) {
        notify_process_group(self.pgid, SIGKILL);
        wait_group_gone(self.pgid, GROUP_GONE_TIMEOUT);
    }

    fn stop_gracefully(&self) {
        if self.pgid <= 0 {
            return;
        }
        notify_process_group(self.pgid, SIGTERM);
        if !wait_group_gone(self.pgid, STOP_GRACE_TIMEOUT) {
            notify_process_group(self.pgid, SIGKILL);
            wait_group_gone(self.pgid, GROUP_GONE_TIMEOUT);
        }
    }

    pub(crate) fn terminate_for_interruption(&self) {
        if matches!(self.kind, DotnetOperationKind::Run) {
            self.stop_gracefully();
        } else {
            self.terminate_now();
        }
    }

    fn finalize_after_claim(
        &self,
        state: DotnetOperationState,
        exit_code: Option<i32>,
        summary: String,
        extra_line: Option<(OutputStreamKind, String)>,
        final_problems: Option<DotnetBuildProblemsUpdated>,
    ) {
        let elapsed_ms = self.started_at.elapsed().as_millis() as u64;
        self.emission.finish_terminal(|| {
            if let Some((stream, text)) = extra_line {
                self.append_output_unchecked(stream, text);
            }
            if let Some(problems) = final_problems {
                events::dispatch(Event::DotnetBuildProblemsUpdated(problems));
            }
            {
                let mut runtime = lock(&self.runtime);
                runtime.state = state;
                runtime.exit_code = exit_code;
                runtime.elapsed_ms = elapsed_ms;
                runtime.summary_message = summary.clone();
            }
            {
                let mut store = lock(&self.transcripts);
                store.mark_completed(self.id, summary);
            }
            let snapshot = self.snapshot();
            events::dispatch(Event::DotnetOperationChanged(snapshot));
        });
    }

    pub(crate) fn finish_interrupted(&self, reason_suffix: &str) {
        match self.kind {
            DotnetOperationKind::Run => {
                let tag = self.session_tag.clone().unwrap_or_default();
                let line = format!("Session {tag} stopped{reason_suffix}.");
                self.finalize_after_claim(
                    DotnetOperationState::Stopped,
                    None,
                    line.clone(),
                    Some((OutputStreamKind::Stdout, line)),
                    None,
                );
            }
            DotnetOperationKind::Restore => self.finalize_after_claim(
                DotnetOperationState::Cancelled,
                None,
                format!("Restore cancelled{reason_suffix}."),
                None,
                None,
            ),
            DotnetOperationKind::Build => self.finalize_after_claim(
                DotnetOperationState::Cancelled,
                None,
                format!("Build cancelled{reason_suffix}."),
                None,
                None,
            ),
        }
    }

    fn finish_stopped_by_user(&self) {
        let tag = self.session_tag.clone().unwrap_or_default();
        let line = format!("Session {tag} stopped by user.");
        self.finalize_after_claim(
            DotnetOperationState::Stopped,
            None,
            line.clone(),
            Some((OutputStreamKind::Stdout, line)),
            None,
        );
    }
}

struct DotnetEmission {
    state: Mutex<EmitState>,
    changed: Condvar,
}

struct EmitState {
    terminal_claimed: bool,
    in_flight: HashMap<ThreadId, usize>,
}

impl DotnetEmission {
    fn new() -> Self {
        Self {
            state: Mutex::new(EmitState {
                terminal_claimed: false,
                in_flight: HashMap::new(),
            }),
            changed: Condvar::new(),
        }
    }

    fn claim(&self) -> bool {
        let mut state = lock(&self.state);
        if state.terminal_claimed {
            false
        } else {
            state.terminal_claimed = true;
            true
        }
    }

    fn is_claimed(&self) -> bool {
        lock(&self.state).terminal_claimed
    }

    fn run_nonterminal(&self, f: impl FnOnce()) -> bool {
        let current = thread::current().id();
        {
            let mut state = lock(&self.state);
            if state.terminal_claimed {
                return false;
            }
            *state.in_flight.entry(current).or_insert(0) += 1;
        }
        let _guard = DotnetInFlightGuard {
            emission: self,
            thread: current,
        };
        f();
        true
    }

    fn finish_terminal(&self, f: impl FnOnce()) {
        let current = thread::current().id();
        {
            let mut state = lock(&self.state);
            loop {
                let has_other = state
                    .in_flight
                    .iter()
                    .any(|(thread, count)| *thread != current && *count > 0);
                if !has_other {
                    break;
                }
                state = self
                    .changed
                    .wait(state)
                    .unwrap_or_else(|poisoned| poisoned.into_inner());
            }
        }
        f();
    }
}

struct DotnetInFlightGuard<'a> {
    emission: &'a DotnetEmission,
    thread: ThreadId,
}

impl Drop for DotnetInFlightGuard<'_> {
    fn drop(&mut self) {
        let mut state = lock(&self.emission.state);
        if let Some(count) = state.in_flight.get_mut(&self.thread) {
            *count -= 1;
            if *count == 0 {
                state.in_flight.remove(&self.thread);
            }
        }
        self.emission.changed.notify_all();
    }
}

struct SpawnedOperation {
    op: Arc<DotnetOperation>,
    snapshot: DotnetOperationSnapshot,
    child_slot: Arc<Mutex<Option<Child>>>,
    header: String,
}

enum PreparedStart {
    Spawned(SpawnedOperation),
    LoadFailed {
        op: Arc<DotnetOperation>,
        lines: Vec<(OutputStreamKind, String)>,
        detail: String,
    },
}

pub(crate) fn start_restore(
    tools: &WorkspaceTools,
    request: DotnetRestoreRequest,
) -> DotnetOperationStartResult {
    let workspace = tools.workspace_dir().to_path_buf();
    let workspace_path = path_display(&workspace);
    let prepared = {
        let mut inner = lock(tools.inner_arc());
        if inner.closed {
            return rejected(tools.closed_message(Some("restore")));
        }
        if !inner.trusted || !tools.valid_workspace() {
            return rejected(tools.restricted_message(Some("restore")));
        }
        let id = inner.allocate_id();
        let header = format!("Restoring {}...", request.target_name);
        let target_display = format_target_display(&request.target_name, request.framework.as_deref());
        let default_project_path = project_file_path(&request.target_path);
        let spec = OperationSpec {
            kind: DotnetOperationKind::Restore,
            captured_target_name: request.target_name.clone(),
            captured_target_path: request.target_path.clone(),
            captured_configuration: None,
            captured_framework: request.framework.clone(),
            captured_profile_name: None,
            session_tag: None,
            target_display,
            default_project_path,
            initial_summary: header.clone(),
        };
        let mut command = dotnet(&workspace);
        command
            .arg("restore")
            .arg(&request.target_path)
            .arg("-nr:false");
        prepare_process_operation(&mut inner, &workspace, &workspace_path, id, spec, header, command)
    };
    match prepared {
        PreparedStart::Spawned(spawned) => finish_spawned(tools, "restore", spawned),
        PreparedStart::LoadFailed { op, lines, detail } => complete_launch_failure(op, lines, detail),
    }
}

pub(crate) fn start_build(
    tools: &WorkspaceTools,
    request: DotnetBuildRequest,
) -> DotnetOperationStartResult {
    let workspace = tools.workspace_dir().to_path_buf();
    let workspace_path = path_display(&workspace);
    let prepared = {
        let mut inner = lock(tools.inner_arc());
        if inner.closed {
            return rejected(tools.closed_message(Some("build")));
        }
        if !inner.trusted || !tools.valid_workspace() {
            return rejected(tools.restricted_message(Some("build")));
        }
        let id = inner.allocate_id();
        let header = format!("Building {}...", request.target_name);
        let target_display = format_target_display(&request.target_name, request.framework.as_deref());
        let default_project_path = match request.target_kind {
            DotnetTargetKind::Project => Some(PathBuf::from(&request.target_path)),
            DotnetTargetKind::Solution => None,
        };
        let spec = OperationSpec {
            kind: DotnetOperationKind::Build,
            captured_target_name: request.target_name.clone(),
            captured_target_path: request.target_path.clone(),
            captured_configuration: Some(request.configuration.as_str().to_string()),
            captured_framework: request.framework.clone(),
            captured_profile_name: None,
            session_tag: None,
            target_display,
            default_project_path,
            initial_summary: header.clone(),
        };
        let mut command = dotnet(&workspace);
        command.arg("build").arg(&request.target_path);
        command.arg("-c").arg(request.configuration.as_str());
        if matches!(request.target_kind, DotnetTargetKind::Project) {
            if let Some(framework) = request
                .framework
                .as_deref()
                .map(str::trim)
                .filter(|value| !value.is_empty())
            {
                command.arg("-f").arg(framework);
            }
        }
        command
            .arg("-nr:false")
            .arg("-p:UseSharedCompilation=false");
        prepare_process_operation(&mut inner, &workspace, &workspace_path, id, spec, header, command)
    };
    match prepared {
        PreparedStart::Spawned(spawned) => finish_spawned(tools, "build", spawned),
        PreparedStart::LoadFailed { op, lines, detail } => complete_launch_failure(op, lines, detail),
    }
}

pub(crate) fn start_run(
    tools: &WorkspaceTools,
    request: DotnetRunRequest,
) -> DotnetOperationStartResult {
    let workspace = tools.workspace_dir().to_path_buf();
    let workspace_path = path_display(&workspace);
    let prepared = {
        let mut inner = lock(tools.inner_arc());
        if inner.closed {
            return rejected(tools.closed_message(Some("run")));
        }
        if !inner.trusted || !tools.valid_workspace() {
            return rejected(tools.restricted_message(Some("run")));
        }

        let requested = Path::new(&request.project_path);
        let discovered = targets::discover_dotnet_targets(requested);
        let canonical_requested = fs::canonicalize(requested).unwrap_or_else(|_| requested.to_path_buf());
        let normalized_request = request.project_path.replace('\\', "/");
        let Some(descriptor) = discovered.targets.into_iter().find(|target| {
            Path::new(&target.path) == canonical_requested
                || target.path == normalized_request
                || target.id == request.project_path
        }) else {
            return rejected(format!(
                "Project '{}' was not found in the workspace.",
                request.project_path
            ));
        };
        if !descriptor.is_runnable {
            let reason = descriptor
                .unavailable_reason
                .clone()
                .unwrap_or_else(|| format!("{} is not runnable.", descriptor.name));
            return rejected(reason);
        }

        let requested_framework = request
            .framework
            .as_deref()
            .map(str::trim)
            .filter(|value| !value.is_empty());
        let framework = match requested_framework {
            Some(framework) => {
                if descriptor.frameworks.iter().any(|candidate| candidate == framework) {
                    Some(framework.to_string())
                } else {
                    return rejected(format!(
                        "Framework {framework} is not targeted by {}.",
                        descriptor.name
                    ));
                }
            }
            None => descriptor.frameworks.first().cloned(),
        };

        let resolved = match resolve_launch_profile(
            Path::new(&descriptor.path),
            Some(&workspace),
            request.profile_name.as_deref(),
        ) {
            Ok(resolved) => resolved,
            Err(error) => {
                return DotnetOperationStartResult {
                    started: false,
                    operation_id: 0,
                    snapshot: None,
                    rejection_reason: Some(error.message.clone()),
                    profile_error: Some(error),
                };
            }
        };

        let session_tag = next_session_tag(&inner);
        let id = inner.allocate_id();
        let fw_label = framework_label(framework.as_deref());
        let spec = OperationSpec {
            kind: DotnetOperationKind::Run,
            captured_target_name: descriptor.name.clone(),
            captured_target_path: descriptor.path.clone(),
            captured_configuration: Some(request.configuration.as_str().to_string()),
            captured_framework: framework.clone(),
            captured_profile_name: Some(resolved.name.clone()),
            session_tag: Some(session_tag.clone()),
            target_display: format_target_display(&descriptor.name, framework.as_deref()),
            default_project_path: Some(PathBuf::from(&descriptor.path)),
            initial_summary: format!("Session {session_tag} running."),
        };

        match prepare_run_command(
            &workspace,
            &descriptor,
            &resolved,
            &framework,
            request.configuration.as_str(),
        ) {
            Ok(command) => prepare_process_operation(
                &mut inner,
                &workspace,
                &workspace_path,
                id,
                spec,
                format!(
                    "{} · {} · {} · Session {}",
                    descriptor.name, fw_label, resolved.name, session_tag
                ),
                command,
            ),
            Err(detail) => {
                let transcripts = inner.dotnet.transcripts.clone();
                let registry = inner.dotnet.diagnostics.clone();
                lock(&transcripts).create_operation(id);
                let op = Arc::new(DotnetOperation::new(
                    id,
                    &workspace,
                    workspace_path.clone(),
                    spec,
                    transcripts,
                    registry,
                    0,
                    None,
                ));
                let lines = launch_failed_lines(
                    &descriptor.name,
                    &fw_label,
                    &resolved.name,
                    &detail,
                );
                PreparedStart::LoadFailed { op, lines, detail }
            }
        }
    };

    match prepared {
        PreparedStart::Spawned(spawned) => finish_spawned(tools, "run", spawned),
        PreparedStart::LoadFailed { op, lines, detail } => complete_launch_failure(op, lines, detail),
    }
}

pub(crate) fn cancel_or_stop_operation(tools: &WorkspaceTools, id: u64) {
    let op = {
        let inner = lock(tools.inner_arc());
        inner.dotnet.operations.get(&id).cloned()
    };
    let Some(op) = op else {
        return;
    };
    if !op.claim_terminal() {
        return;
    }
    {
        let mut inner = lock(tools.inner_arc());
        inner.dotnet.operations.remove(&id);
    }
    if matches!(op.kind, DotnetOperationKind::Run) {
        op.stop_gracefully();
        op.finish_stopped_by_user();
    } else {
        op.terminate_now();
        let summary = match op.kind {
            DotnetOperationKind::Build => "Build cancelled by user.".to_string(),
            DotnetOperationKind::Restore => "Restore cancelled by user.".to_string(),
            DotnetOperationKind::Run => unreachable!(),
        };
        op.finalize_after_claim(
            DotnetOperationState::Cancelled,
            None,
            summary,
            None,
            None,
        );
    }
}

pub(crate) fn get_operation_transcript(
    tools: &WorkspaceTools,
    id: u64,
) -> Option<OperationTranscriptSnapshot> {
    let transcripts = {
        let inner = lock(tools.inner_arc());
        inner.dotnet.transcripts.clone()
    };
    lock(&transcripts).snapshot(id)
}

pub(crate) fn list_operations(tools: &WorkspaceTools) -> Vec<DotnetOperationSnapshot> {
    let inner = lock(tools.inner_arc());
    inner
        .dotnet
        .operations
        .values()
        .map(|op| op.snapshot())
        .collect()
}

fn rejected(message: String) -> DotnetOperationStartResult {
    DotnetOperationStartResult {
        started: false,
        operation_id: 0,
        snapshot: None,
        rejection_reason: Some(message),
        profile_error: None,
    }
}

fn prepare_process_operation(
    inner: &mut Inner,
    workspace: &Path,
    workspace_path: &str,
    id: u64,
    spec: OperationSpec,
    header: String,
    command: Command,
) -> PreparedStart {
    let transcripts = inner.dotnet.transcripts.clone();
    let registry = inner.dotnet.diagnostics.clone();
    lock(&transcripts).create_operation(id);
    let header_for_events = header.clone();
    let mut command = command;
    command
        .stdin(Stdio::null())
        .stdout(Stdio::piped())
        .stderr(Stdio::piped());
    match spawn_child(command) {
        Ok(child) => {
            let pid = child.id();
            let pgid = pid as i32;
            let op = Arc::new(DotnetOperation::new(
                id,
                workspace,
                workspace_path.to_string(),
                spec,
                transcripts,
                registry,
                pgid,
                Some(pid),
            ));
            let snapshot = op.snapshot();
            inner
                .dotnet
                .operations
                .insert(id, Arc::clone(&op));
            let child_slot = Arc::new(Mutex::new(Some(child)));
            PreparedStart::Spawned(SpawnedOperation {
                op,
                snapshot,
                child_slot,
                header: header_for_events,
            })
        }
        Err(error) => {
            let (detail, lines) = if matches!(spec.kind, DotnetOperationKind::Run) {
                let detail = format!("Failed to launch '{}': {error}.", spec.captured_target_name);
                let fw_label = framework_label(spec.captured_framework.as_deref());
                let profile = spec.captured_profile_name.as_deref().unwrap_or_default();
                let lines = launch_failed_lines(&spec.captured_target_name, &fw_label, profile, &detail);
                (detail, lines)
            } else {
                let action = action_name_for_kind(&spec.kind);
                let detail = spawn_error_message(workspace, action, &error);
                let lines = vec![
                    (OutputStreamKind::Stdout, header),
                    (OutputStreamKind::Stderr, detail.clone()),
                    (
                        OutputStreamKind::Stderr,
                        "Verify your .NET SDK installation and PATH, then try again.".to_string(),
                    ),
                    (
                        OutputStreamKind::Stderr,
                        "No process was started.".to_string(),
                    ),
                ];
                (detail, lines)
            };
            let op = Arc::new(DotnetOperation::new(
                id,
                workspace,
                workspace_path.to_string(),
                spec,
                transcripts,
                registry,
                0,
                None,
            ));
            PreparedStart::LoadFailed { op, lines, detail }
        }
    }
}

fn finish_spawned(
    tools: &WorkspaceTools,
    phase: &'static str,
    spawned: SpawnedOperation,
) -> DotnetOperationStartResult {
    let SpawnedOperation {
        op,
        snapshot,
        child_slot,
        header,
    } = spawned;
    op.append_output(OutputStreamKind::Stdout, header);
    op.emit_running();
    let inner_arc = tools.inner_arc().clone();
    let worker_inner = Arc::clone(&inner_arc);
    let worker_op = Arc::clone(&op);
    let worker_slot = Arc::clone(&child_slot);
    let spawned = thread::Builder::new()
        .name(format!("mink-dotnet-{}", op.id))
        .spawn(move || {
            if let Some(child) = lock(&worker_slot).take() {
                run_worker(worker_inner, worker_op, child);
            }
        });
    match spawned {
        Ok(_) => DotnetOperationStartResult {
            started: true,
            operation_id: op.id,
            snapshot: Some(snapshot),
            rejection_reason: None,
            profile_error: None,
        },
        Err(error) => {
            if let Some(mut child) = lock(&child_slot).take() {
                notify_process_group(op.pgid, SIGKILL);
                let _ = child.kill();
                let _ = child.wait();
            }
            lock(&inner_arc).dotnet.operations.remove(&op.id);
            let message = format!(
                "Could not start .NET {phase} ({error}). Verify your system resources, then retry."
            );
            if op.claim_terminal() {
                op.finalize_after_claim(
                    DotnetOperationState::Failed,
                    None,
                    message.clone(),
                    None,
                    None,
                );
            }
            DotnetOperationStartResult {
                started: false,
                operation_id: op.id,
                snapshot: Some(op.snapshot()),
                rejection_reason: Some(message),
                profile_error: None,
            }
        }
    }
}

fn complete_launch_failure(
    op: Arc<DotnetOperation>,
    lines: Vec<(OutputStreamKind, String)>,
    detail: String,
) -> DotnetOperationStartResult {
    for (stream, line) in lines {
        op.append_output(stream, line);
    }
    if op.claim_terminal() {
        op.finalize_after_claim(
            DotnetOperationState::LaunchFailed,
            None,
            "Launch failed".to_string(),
            None,
            None,
        );
    }
    DotnetOperationStartResult {
        started: false,
        operation_id: op.id,
        snapshot: Some(op.snapshot()),
        rejection_reason: Some(detail),
        profile_error: None,
    }
}

fn run_worker(inner: Arc<Mutex<Inner>>, op: Arc<DotnetOperation>, mut child: Child) {
    let stdout = child
        .stdout
        .take()
        .map(|pipe| Box::new(pipe) as Box<dyn Read + Send>);
    let stderr = child
        .stderr
        .take()
        .map(|pipe| Box::new(pipe) as Box<dyn Read + Send>);
    let stdout_handle = spawn_stream(Arc::clone(&op), stdout, OutputStreamKind::Stdout);
    let stderr_handle = spawn_stream(Arc::clone(&op), stderr, OutputStreamKind::Stderr);

    let wait_result = child.wait();

    // The leader exited (or was killed). Stop any remaining descendants in
    // this operation's process group so inherited pipes close.
    if op.pgid > 0 {
        notify_process_group(op.pgid, SIGKILL);
    }
    if let Some(handle) = stdout_handle {
        let _ = handle.join();
    }
    if let Some(handle) = stderr_handle {
        let _ = handle.join();
    }

    lock(&inner).dotnet.operations.remove(&op.id);
    finalize_worker_outcome(&op, wait_result);
}

fn finalize_worker_outcome(
    op: &Arc<DotnetOperation>,
    wait_result: io::Result<std::process::ExitStatus>,
) {
    let Ok(status) = wait_result else {
        if op.claim_terminal() {
            op.finalize_after_claim(
                DotnetOperationState::Failed,
                None,
                format!(
                    "{} could not be waited on. Retry the action.",
                    capitalize_action(op.action_name())
                ),
                None,
                None,
            );
        }
        return;
    };

    match op.kind {
        DotnetOperationKind::Restore => {
            if !op.claim_terminal() {
                return;
            }
            let (errors, warnings) = op.counts();
            let (state, summary) = if status.success() {
                (
                    DotnetOperationState::Succeeded,
                    format!("Restore succeeded.  {warnings} warning(s), {errors} error(s)."),
                )
            } else {
                (
                    DotnetOperationState::Failed,
                    format!("Restore failed.  {errors} error(s), {warnings} warning(s)."),
                )
            };
            op.finalize_after_claim(state, status.code(), summary, None, None);
        }
        DotnetOperationKind::Build => {
            if !op.claim_terminal() {
                return;
            }
            let final_problems = op.build_final_update();
            let (errors, warnings) = op.counts();
            let (state, summary) = if status.success() {
                (
                    DotnetOperationState::Succeeded,
                    format!("Build succeeded.  {warnings} warning(s), {errors} error(s)."),
                )
            } else {
                (
                    DotnetOperationState::Failed,
                    format!("Build failed.  {errors} error(s), {warnings} warning(s)."),
                )
            };
            op.finalize_after_claim(
                state,
                status.code(),
                summary,
                None,
                Some(final_problems),
            );
        }
        DotnetOperationKind::Run => {
            if !op.claim_terminal() {
                return;
            }
            let elapsed_secs = op.started_at.elapsed().as_secs_f64();
            let (line, summary, stream) = match status.code() {
                Some(code) => (
                    format!("Process exited with code {code} after {:.1} s.", elapsed_secs),
                    format!("Process exited with code {code}."),
                    if code == 0 {
                        OutputStreamKind::Stdout
                    } else {
                        OutputStreamKind::Stderr
                    },
                ),
                None => {
                    let signal = status_signal(status);
                    (
                        format!("Process terminated by signal {signal} after {:.1} s.", elapsed_secs),
                        format!("Process terminated by signal {signal}."),
                        OutputStreamKind::Stderr,
                    )
                }
            };
            op.finalize_after_claim(
                DotnetOperationState::Exited,
                status.code(),
                summary,
                Some((stream, line)),
                None,
            );
        }
    }
}


fn spawn_stream(
    op: Arc<DotnetOperation>,
    pipe: Option<Box<dyn Read + Send>>,
    stream: OutputStreamKind,
) -> Option<JoinHandle<()>> {
    let pipe = pipe?;
    let name = format!(
        "mink-dotnet-{}-{}",
        op.id,
        if stream == OutputStreamKind::Stdout {
            "out"
        } else {
            "err"
        }
    );
    thread::Builder::new()
        .name(name)
        .spawn(move || {
            let mut reader = pipe;
            let mut assembler = LineAssembler::new();
            let mut buffer = [0u8; READ_CHUNK_BYTES];
            loop {
                match reader.read(&mut buffer) {
                    Ok(0) => break,
                    Ok(read) => {
                        for line in assembler.push_chunk(&buffer[..read]) {
                            op.handle_line(stream, line);
                        }
                    }
                    Err(error) if error.kind() == io::ErrorKind::Interrupted => continue,
                    Err(_) => break,
                }
            }
            if let Some(line) = assembler.finish() {
                op.handle_line(stream, line);
            }
        })
        .ok()
}

fn prepare_run_command(
    workspace: &Path,
    descriptor: &targets::DotnetTargetDescriptor,
    resolved: &ResolvedLaunchProfile,
    framework: &Option<String>,
    configuration: &str,
) -> Result<Command, String> {
    let working_directory = &resolved.working_directory;
    if !working_directory.is_dir() {
        return Err(format!(
            "Failed to launch '{}': working directory does not exist at {}.",
            descriptor.name,
            path_display(working_directory)
        ));
    }
    let project_dir = Path::new(&descriptor.path)
        .parent()
        .map(Path::to_path_buf)
        .unwrap_or_else(|| workspace.to_path_buf());

    let mut command = if resolved
        .command_name
        .eq_ignore_ascii_case("Executable")
        && resolved.executable_path.is_some()
    {
        let executable = resolved.executable_path.as_ref().unwrap();
        let Some(resolved_executable) = resolve_executable(executable, working_directory) else {
            return Err(format!(
                "Failed to launch '{}': executable not found at {}.",
                descriptor.name,
                display_relative(executable, workspace, &project_dir)
            ));
        };
        let mut command = Command::new(resolved_executable);
        command.args(&resolved.args);
        command
    } else {
        let base_out = descriptor
            .output_path
            .as_deref()
            .map(PathBuf::from)
            .unwrap_or_else(|| PathBuf::from("bin").join(configuration));
        let mut out_dir = if base_out.is_absolute() {
            base_out
        } else {
            project_dir.join(base_out)
        };
        if descriptor.append_target_framework_to_output_path {
            if let Some(framework) = framework.as_deref() {
                out_dir = out_dir.join(framework);
            }
        }
        let dll = out_dir.join(format!("{}.dll", descriptor.assembly_name));
        let apphost = out_dir.join(&descriptor.assembly_name);
        if let Some(command) = build_project_launch_command(working_directory, &dll, &apphost, &resolved.args) {
            command
        } else if let Some(command) = find_artifacts_launch_command(
            workspace,
            descriptor,
            framework.as_deref(),
            configuration,
            working_directory,
            &resolved.args,
        ) {
            command
        } else if let Some(command) = find_output_subdir_launch_command(
            &out_dir,
            &descriptor.assembly_name,
            working_directory,
            &resolved.args,
        ) {
            command
        } else {
            return Err(format!(
                "Failed to launch '{}': executable not found at {}.",
                descriptor.name,
                display_relative(&dll, workspace, &project_dir)
            ));
        }
    };

    if let Some(url) = resolved.application_url.as_deref()
        && !resolved
            .environment
            .iter()
            .any(|(key, _)| key.eq_ignore_ascii_case("ASPNETCORE_URLS"))
    {
        command.env("ASPNETCORE_URLS", url);
    }
    // Real unmasked profile values go only to the child process environment.
    for (key, value) in &resolved.environment {
        command.env(key, value);
    }
    command.current_dir(working_directory);
    Ok(command)
}

fn build_project_launch_command(
    working_directory: &Path,
    dll: &Path,
    apphost: &Path,
    args: &[String],
) -> Option<Command> {
    if dll.is_file() {
        let mut command = dotnet(working_directory);
        command.arg("exec").arg(dll);
        command.args(args);
        Some(command)
    } else if apphost.is_file() {
        let mut command = Command::new(apphost);
        command.args(args);
        Some(command)
    } else {
        None
    }
}

fn find_artifacts_launch_command(
    workspace: &Path,
    descriptor: &targets::DotnetTargetDescriptor,
    framework: Option<&str>,
    configuration: &str,
    working_directory: &Path,
    args: &[String],
) -> Option<Command> {
    let artifacts_root = targets::resolve_artifacts_root(Path::new(&descriptor.path), Some(workspace))?;
    let project_stem = Path::new(&descriptor.path)
        .file_stem()
        .map(|s| s.to_string_lossy().into_owned())
        .filter(|s| !s.is_empty())
        .unwrap_or_else(|| descriptor.assembly_name.clone());
    let config_lower = configuration.to_ascii_lowercase();
    let bin_root = artifacts_root.join("bin").join(&project_stem);

    let mut candidates = Vec::with_capacity(4);
    candidates.push(bin_root.join(&config_lower));
    if let Some(fw) = framework.map(str::trim).filter(|v| !v.is_empty()) {
        candidates.push(bin_root.join(format!("{config_lower}_{fw}")));
    }
    candidates.push(bin_root.join(configuration));
    if let Some(fw) = framework.map(str::trim).filter(|v| !v.is_empty()) {
        candidates.push(bin_root.join(configuration).join(fw));
    }

    for candidate in candidates {
        let dll = candidate.join(format!("{}.dll", descriptor.assembly_name));
        let apphost = candidate.join(&descriptor.assembly_name);
        if let Some(command) = build_project_launch_command(working_directory, &dll, &apphost, args) {
            return Some(command);
        }
    }

    // When framework is omitted (e.g. inherited from an imported props file)
    // or a RID pivot sits inside the artifacts folder, scan matching pivots.
    let prefix = format!("{config_lower}_");
    let mut best: Option<(SystemTime, bool, PathBuf)> = None;
    let Ok(entries) = fs::read_dir(&bin_root) else {
        return None;
    };
    for entry in entries.flatten() {
        let path = entry.path();
        if !path.is_dir() {
            continue;
        }
        let name = entry.file_name().to_string_lossy().to_ascii_lowercase();
        if name != config_lower && !name.starts_with(&prefix) {
            continue;
        }
        consider_binary_in_dir(&path, &descriptor.assembly_name, &mut best);
        if let Ok(children) = fs::read_dir(&path) {
            for child in children.flatten() {
                let child_path = child.path();
                if !child_path.is_dir() {
                    continue;
                }
                let child_name = child.file_name().to_string_lossy().to_ascii_lowercase();
                if child_name == "ref" || child_name == "refint" {
                    continue;
                }
                consider_binary_in_dir(&child_path, &descriptor.assembly_name, &mut best);
            }
        }
    }
    best.map(|(_, is_dll, binary)| command_for_binary(working_directory, &binary, is_dll, args))
}

fn find_output_subdir_launch_command(
    out_dir: &Path,
    assembly_name: &str,
    working_directory: &Path,
    args: &[String],
) -> Option<Command> {
    let mut best: Option<(SystemTime, bool, PathBuf)> = None;
    let Ok(first_level) = fs::read_dir(out_dir) else {
        return None;
    };
    for entry in first_level.flatten() {
        let path = entry.path();
        if !path.is_dir() {
            continue;
        }
        let name = entry.file_name().to_string_lossy().to_ascii_lowercase();
        if name == "ref" || name == "refint" {
            continue;
        }
        consider_binary_in_dir(&path, assembly_name, &mut best);
        if let Ok(second_level) = fs::read_dir(&path) {
            for child in second_level.flatten() {
                let child_path = child.path();
                if !child_path.is_dir() {
                    continue;
                }
                let child_name = child.file_name().to_string_lossy().to_ascii_lowercase();
                if child_name == "ref" || child_name == "refint" {
                    continue;
                }
                consider_binary_in_dir(&child_path, assembly_name, &mut best);
            }
        }
    }
    best.map(|(_, is_dll, binary)| command_for_binary(working_directory, &binary, is_dll, args))
}

fn consider_binary_in_dir(
    dir: &Path,
    assembly_name: &str,
    best: &mut Option<(SystemTime, bool, PathBuf)>,
) {
    let dll = dir.join(format!("{assembly_name}.dll"));
    if dll.is_file() {
        let mtime = fs::metadata(&dll)
            .and_then(|m| m.modified())
            .unwrap_or(UNIX_EPOCH);
        let replace = match best {
            None => true,
            Some((prev_mtime, prev_is_dll, _)) => mtime > *prev_mtime || (mtime == *prev_mtime && !*prev_is_dll),
        };
        if replace {
            *best = Some((mtime, true, dll));
        }
        return;
    }
    let apphost = dir.join(assembly_name);
    if apphost.is_file() {
        let mtime = fs::metadata(&apphost)
            .and_then(|m| m.modified())
            .unwrap_or(UNIX_EPOCH);
        let replace = match best {
            None => true,
            Some((prev_mtime, _, _)) => mtime > *prev_mtime,
        };
        if replace {
            *best = Some((mtime, false, apphost));
        }
    }
}

fn command_for_binary(working_directory: &Path, binary: &Path, is_dll: bool, args: &[String]) -> Command {
    if is_dll {
        let mut command = dotnet(working_directory);
        command.arg("exec").arg(binary);
        command.args(args);
        command
    } else {
        let mut command = Command::new(binary);
        command.args(args);
        command
    }
}

fn resolve_executable(executable: &Path, working_directory: &Path) -> Option<PathBuf> {
    if executable.is_absolute() {
        return executable.is_file().then(|| executable.to_path_buf());
    }
    let raw = executable.to_string_lossy();
    if raw.contains('/') || raw.contains('\\') {
        let candidate = working_directory.join(executable);
        return candidate.is_file().then_some(candidate);
    }
    let candidate = working_directory.join(executable);
    if candidate.is_file() {
        return Some(candidate);
    }
    let path_value = std::env::var_os("PATH")?;
    for directory in std::env::split_paths(&path_value) {
        let candidate = directory.join(executable);
        if candidate.is_file() {
            return Some(candidate);
        }
    }
    None
}

fn launch_failed_lines(
    project_name: &str,
    framework_label: &str,
    profile_name: &str,
    detail: &str,
) -> Vec<(OutputStreamKind, String)> {
    vec![
        (
            OutputStreamKind::Stdout,
            format!("Launching {project_name} · {framework_label} · {profile_name}"),
        ),
        (OutputStreamKind::Stderr, detail.to_string()),
        (
            OutputStreamKind::Stderr,
            "Build the project or choose another launch profile, then try again.".to_string(),
        ),
        (
            OutputStreamKind::Stderr,
            "No process was started.".to_string(),
        ),
    ]
}

fn display_relative(path: &Path, workspace: &Path, project_dir: &Path) -> String {
    if let Ok(relative) = path.strip_prefix(workspace) {
        return relative.to_string_lossy().replace('\\', "/");
    }
    if let Ok(relative) = path.strip_prefix(project_dir) {
        return relative.to_string_lossy().replace('\\', "/");
    }
    path_display(path)
}

fn path_display(path: &Path) -> String {
    path.to_string_lossy().replace('\\', "/")
}

fn framework_label(framework: Option<&str>) -> String {
    framework
        .map(str::trim)
        .filter(|value| !value.is_empty())
        .unwrap_or("-")
        .to_string()
}

fn format_target_display(name: &str, framework: Option<&str>) -> String {
    let framework = framework.map(str::trim).filter(|value| !value.is_empty());
    match framework {
        Some(framework) if !name.trim().is_empty() => format!("{name} · {framework}"),
        Some(framework) => framework.to_string(),
        None => name.to_string(),
    }
}

fn project_file_path(target_path: &str) -> Option<PathBuf> {
    let path = Path::new(target_path);
    let extension = path
        .extension()
        .and_then(|value| value.to_str())
        .map(str::to_ascii_lowercase);
    match extension.as_deref() {
        Some("csproj" | "fsproj" | "vbproj") => Some(path.to_path_buf()),
        _ => None,
    }
}

fn action_name_for_kind(kind: &DotnetOperationKind) -> &'static str {
    match kind {
        DotnetOperationKind::Restore => "restore",
        DotnetOperationKind::Build => "build",
        DotnetOperationKind::Run => "run",
    }
}

fn capitalize_action(action: &str) -> String {
    let mut chars = action.chars();
    match chars.next() {
        Some(first) => format!("{}{}", first.to_ascii_uppercase(), chars.as_str()),
        None => String::new(),
    }
}

fn next_session_tag(inner: &Inner) -> String {
    let active_tags: HashSet<String> = inner
        .dotnet
        .operations
        .values()
        .filter_map(|op| op.session_tag.clone())
        .collect();
    let nanos = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|duration| duration.subsec_nanos())
        .unwrap_or(0);
    let op_hint = inner.next_id;
    loop {
        let counter = SESSION_COUNTER.fetch_add(1, Ordering::Relaxed) as u64;
        let raw = counter
            .wrapping_mul(0x9E37)
            .wrapping_add(op_hint)
            .wrapping_add((nanos as u64) & 0xFF);
        let tag = format!("{:04X}", (raw & 0xFFFF) as u16);
        if !active_tags.contains(&tag) {
            return tag;
        }
    }
}

fn spawn_child(mut command: Command) -> io::Result<Child> {
    #[cfg(unix)]
    {
        use std::os::unix::process::CommandExt;
        command.process_group(0);
        // Dispatch workers can mask SIGCHLD; MSBuild needs it to reap the C# compiler.
        unsafe {
            command.pre_exec(|| {
                let mut signals = std::mem::zeroed();
                libc::sigemptyset(&mut signals);
                libc::sigaddset(&mut signals, libc::SIGCHLD);
                if libc::sigprocmask(libc::SIG_UNBLOCK, &signals, std::ptr::null_mut()) != 0 {
                    return Err(io::Error::last_os_error());
                }
                Ok(())
            });
        }
    }
    command.spawn()
}

fn spawn_error_message(workspace: &Path, action: &str, error: &io::Error) -> String {
    if error.kind() == io::ErrorKind::NotFound && workspace.is_dir() {
        format!("dotnet was not found on PATH. {INSTALL}")
    } else if !workspace.is_dir() {
        format!(
            "Workspace directory {} is not accessible. Reopen the folder, then retry '{action}'.",
            workspace.display()
        )
    } else {
        format!(
            "dotnet could not be started for '{action}' ({error}). Verify your .NET SDK installation and PATH, then retry."
        )
    }
}

#[cfg(unix)]
fn status_signal(status: std::process::ExitStatus) -> i32 {
    use std::os::unix::process::ExitStatusExt;
    status.signal().unwrap_or(0)
}

#[cfg(not(unix))]
fn status_signal(_status: std::process::ExitStatus) -> i32 {
    0
}

#[cfg(unix)]
fn notify_process_group(pgid: i32, signal: i32) {
    if pgid <= 0 {
        return;
    }
    unsafe {
        libc::kill(-pgid, signal);
    }
}

#[cfg(not(unix))]
fn notify_process_group(_pgid: i32, _signal: i32) {}

#[cfg(unix)]
fn wait_group_gone(pgid: i32, timeout: Duration) -> bool {
    if pgid <= 0 {
        return true;
    }
    let deadline = Instant::now() + timeout;
    loop {
        let rc = unsafe { libc::kill(-pgid, 0) };
        if rc != 0 {
            let error = io::Error::last_os_error().raw_os_error().unwrap_or(0);
            if error == libc::ESRCH {
                return true;
            }
        }
        if Instant::now() >= deadline {
            return false;
        }
        thread::sleep(Duration::from_millis(2));
    }
}

#[cfg(not(unix))]
fn wait_group_gone(_pgid: i32, _timeout: Duration) -> bool {
    true
}
