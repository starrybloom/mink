//! Workspace-scoped external tool execution with trust gates, tracked
//! operations, process-group cancellation and persistent per-workspace trust
//! decisions.
//!
//! Workspaces open restricted: nothing executes until `grant()` is explicitly
//! called for that exact canonical workspace path. Trust decisions persist in
//! the workspace's storage directory, so reopening a workspace keeps the last
//! decision (including a revocation) until another explicit grant.

use std::collections::{BTreeMap, HashMap, HashSet};
use std::ffi::OsString;
use std::fmt::Write as _;
use std::fs::{self, OpenOptions};
use std::io::{BufRead, BufReader, ErrorKind, Read, Write};
use std::path::{Path, PathBuf};
use std::process::{Child, Stdio};
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::{Arc, Condvar, LazyLock, Mutex, MutexGuard, Weak};
use std::thread::{self, JoinHandle, ThreadId};
use std::time::{Duration, Instant, SystemTime, UNIX_EPOCH};

pub use crate::capability::ToolStatus;
use crate::capability::{INSTALL, dotnet, probe_sdk};
use crate::dotnet::profiles::{self, DotnetLaunchProfilesReport};
use crate::dotnet::runner::{
    self, DotnetBuildRequest, DotnetOperationStartResult, DotnetRestoreRequest, DotnetRunRequest,
};
use crate::dotnet::targets::{
    self, DotnetConfiguration, DotnetTargetSelection, DotnetTargetSelectionResult,
    DotnetWorkspaceTargets,
};
use crate::dotnet::transcript::OperationTranscriptSnapshot;
use crate::dotnet::unsaved::{self, DirtyDocumentInput, UnsavedResolution};
use crate::events::{
    DotnetOperationSnapshot, NugetMutationEvent, NugetMutationKind, NugetMutationState,
    NugetMutationStep, NugetPackageDetailsEvent, NugetSearchEvent, NugetSearchOutcome,
    NugetUpdateCheckEvent, NugetUpdateCheckState,
};
use crate::nuget::client::{perform_fetch_package_details, perform_search, perform_update_check};
use crate::nuget::mutations::{
    NugetBatchUpdateRequest, NugetInstallRequest, NugetRemoveRequest, NugetUpdateRequest,
    perform_batch_update, perform_install, perform_remove, perform_update, preview_update,
    production_restore_runner,
};
use crate::nuget::{NugetOperationTag, NugetState};
use crate::testing::*;

mod trust;
pub use trust::{TrustedWorkspace, revoke_workspace_trust, trusted_workspaces};

const SUPPORTED_ACTIONS: [&str; 2] = ["build", "check"];
const MAX_PROGRESS_BYTES: usize = 4096;
const MAX_TAIL_CHARS: usize = 400;
const GROUP_GONE_TIMEOUT: Duration = Duration::from_millis(300);
// Previous grants covered a different toolchain. Require explicit consent for MSBuild.
const TRUST_FILE_NAME: &str = "dotnet-workspace-trust";

/// Listener for a workspace tool operation.
///
/// Kinds are `progress`, `success`, `failure` and `cancelled`. A blocked
/// `start` reports a `failure` with id `0` explaining what is required and
/// launches nothing. Every accepted operation delivers exactly one terminal
/// event (`success`, `failure` or `cancelled`) to its listener.
#[uniffi::export(with_foreign)]
pub trait ToolListener: Send + Sync {
    fn on_tool_event(&self, id: u64, kind: String, message: String);
}

pub(crate) fn lock<T>(mutex: &Mutex<T>) -> MutexGuard<'_, T> {
    mutex
        .lock()
        .unwrap_or_else(|poisoned| poisoned.into_inner())
}

/// Handle to one workspace's trust state and tool operations.
#[derive(uniffi::Object)]
pub struct WorkspaceTools {
    workspace: PathBuf,
    target: Option<PathBuf>,
    storage_dir: PathBuf,
    inner: Arc<Mutex<Inner>>,
}

// Policy changes reach every window, while process ownership stays per visit.
type Sessions = HashMap<(PathBuf, PathBuf), Vec<Weak<Mutex<Inner>>>>;
static SESSIONS: LazyLock<Mutex<Sessions>> = LazyLock::new(Mutex::default);

pub(crate) struct Inner {
    probe: Option<Arc<Mutex<Option<Child>>>>,
    pub(crate) trusted: bool,
    pub(crate) closed: bool,
    pub(crate) next_id: u64,
    ops: BTreeMap<u64, Arc<Operation>>,
    pub(crate) dotnet: runner::DotnetState,
    pub(crate) nuget: NugetState,
    pub(crate) testing: crate::testing::TestingState,
    #[allow(dead_code)]
    pub(crate) debug: crate::debug::DebugState,
}

impl Inner {
    pub(crate) fn allocate_id(&mut self) -> u64 {
        let id = self.next_id;
        self.next_id = self.next_id.saturating_add(1);
        id
    }
}

#[derive(uniffi::Record)]
pub struct Revocation {
    pub interrupted: Vec<String>,
    pub persisted: bool,
}

enum StartOutcome {
    Started(u64),
    Rejected { id: u64, message: String },
}

#[uniffi::export]
impl WorkspaceTools {
    #[uniffi::constructor]
    pub fn new(path: String, storage_dir: String) -> Arc<Self> {
        let selected = Path::new(&path);
        let (workspace, target) = if selected.is_file() {
            let parent = selected
                .parent()
                .and_then(|dir| dir.canonicalize().ok())
                .unwrap_or_default();
            let target = selected.file_name().map(|name| parent.join(name));
            (parent, target)
        } else {
            (canonical_workspace(&path), None)
        };
        // The build working directory may contain several unrelated projects.
        let scope = target.as_ref().unwrap_or(&workspace);
        let storage_dir = trust::grant_directory(&storage_dir, target.is_some());
        let mut sessions = lock(&SESSIONS);
        sessions.retain(|_, visits| {
            visits.retain(|visit| visit.strong_count() > 0);
            !visits.is_empty()
        });
        let inner = Arc::new(Mutex::new(Inner {
            trusted: workspace.is_dir()
                && is_persistently_trusted(&storage_dir, scope)
                && fs::canonicalize(scope).is_ok_and(|path| path == *scope),
            closed: false,
            probe: None,
            next_id: 1,
            ops: BTreeMap::new(),
            dotnet: runner::DotnetState::new(),
            nuget: NugetState::new(),
            testing: crate::testing::TestingState::new(
                crate::nuget::path_to_string(&workspace),
                storage_dir.clone(),
            ),
            debug: crate::debug::DebugState::new(
                crate::nuget::path_to_string(&workspace),
                storage_dir.clone(),
            ),
        }));
        sessions
            .entry((storage_dir.clone(), scope.clone()))
            .or_default()
            .push(Arc::downgrade(&inner));
        Arc::new(Self {
            workspace,
            target,
            storage_dir,
            inner,
        })
    }

    /// Whether this canonical workspace is currently trusted. New workspaces
    /// default to restricted.
    pub fn is_trusted(&self) -> bool {
        lock(&self.inner).trusted
    }

    /// Persists explicit trust for this canonical workspace. Returns `false`
    /// if the decision could not be persisted or the workspace is closed.
    pub fn grant(&self) -> bool {
        let sessions = lock(&SESSIONS);
        if lock(&self.inner).closed
            || !self.valid_workspace()
            || persist_decision(&self.storage_dir, self.trust_scope(), true).is_err()
        {
            return false;
        }
        for visit in self.visits(&sessions) {
            let mut inner = lock(&visit);
            inner.trusted = !inner.closed;
        }
        true
    }

    /// Revokes trust immediately, stops all active operations owned by this
    /// workspace and returns the names of interrupted operations.
    pub fn revoke(&self) -> Revocation {
        trust::revoke(&self.storage_dir, self.trust_scope())
    }

    /// Stops all owned processes and ignores late output. The trust decision
    /// is left untouched; reopening the workspace reads the persisted value.
    pub fn close(&self) {
        let (ops, claimed, dotnet_ops, dotnet_claimed, testing_shutdown, debug_shutdown) = {
            let mut inner = lock(&self.inner);
            if inner.closed {
                return;
            }
            inner.closed = true;
            inner.trusted = false;
            stop_probe(&mut inner);
            let ops: Vec<Arc<Operation>> = inner.ops.values().cloned().collect();
            let mut claimed = Vec::new();
            for op in &ops {
                if op.emission.claim() {
                    claimed.push(Arc::clone(op));
                }
            }
            let dotnet_ops: Vec<Arc<runner::DotnetOperation>> =
                inner.dotnet.operations.values().cloned().collect();
            let mut dotnet_claimed = Vec::new();
            for op in &dotnet_ops {
                if op.claim_terminal() {
                    dotnet_claimed.push(Arc::clone(op));
                }
            }
            // Workers finish their own cleanup; nothing new can enter.
            inner.ops.clear();
            inner.dotnet.operations.clear();
            inner.nuget.cancel_all();
            let testing_shutdown = crate::testing::shutdown_locked(
                &mut inner,
                " because the workspace was closed",
            );
            let debug_shutdown = crate::debug::shutdown_locked(
                &mut inner,
                " because the workspace was closed",
            );
            (
                ops,
                claimed,
                dotnet_ops,
                dotnet_claimed,
                testing_shutdown,
                debug_shutdown,
            )
        };

        for op in &ops {
            op.terminate_now();
        }
        for op in claimed {
            op.emit_cancelled(" because the workspace was closed");
        }
        for op in &dotnet_ops {
            op.terminate_now();
        }
        for op in dotnet_claimed {
            op.finish_interrupted(" because the workspace was closed");
        }
        crate::testing::finish_shutdown(testing_shutdown);
        crate::debug::finish_shutdown(debug_shutdown);
    }

    /// Cancels a single operation and its entire process group.
    pub fn cancel(&self, id: u64) {
        let op = {
            let inner = lock(&self.inner);
            inner.ops.get(&id).cloned()
        };
        let Some(op) = op else {
            return;
        };
        if !op.emission.claim() {
            // Already finished or already cancelled; never publish a second
            // outcome.
            return;
        }
        op.terminate_now();
        op.emit_cancelled("");
    }

    /// Starts a .NET build or compiler check in this workspace once trusted.
    /// Returns the operation id, or `0` if the workspace is restricted,
    /// closed, or the action is unsupported.
    pub fn start(&self, action: String, listener: Arc<dyn ToolListener>) -> u64 {
        let outcome = {
            let mut inner = lock(&self.inner);
            if inner.closed {
                StartOutcome::Rejected {
                    id: 0,
                    message: self.closed_message(Some(&action)),
                }
            } else if !inner.trusted || !self.valid_workspace() {
                StartOutcome::Rejected {
                    id: 0,
                    message: self.restricted_message(Some(&action)),
                }
            } else if !SUPPORTED_ACTIONS.contains(&action.as_str()) {
                StartOutcome::Rejected {
                    id: 0,
                    message: format!(
                        "Unsupported tool action '{action}'. Supported actions are 'build' and 'check'."
                    ),
                }
            } else {
                let id = inner.allocate_id();
                // Spawn while holding the state lock so a concurrent revoke
                // either rejects this launch completely or cancels it.
                match self.spawn_operation_locked(&mut inner, id, &action, Arc::clone(&listener)) {
                    Ok(()) => StartOutcome::Started(id),
                    Err(message) => StartOutcome::Rejected { id, message },
                }
            }
        };

        match outcome {
            StartOutcome::Started(id) => id,
            StartOutcome::Rejected { id, message } => {
                listener.on_tool_event(id, "failure".to_string(), message);
                id
            }
        }
    }

    /// Checks .NET SDK availability only for a trusted, open workspace.
    /// Restricted or closed workspaces return `state = "blocked"` without
    /// launching or probing anything.
    pub fn check_tool(&self) -> ToolStatus {
        let mut inner = lock(&self.inner);
        if inner.closed {
            return ToolStatus {
                state: "blocked".to_string(),
                message: self.closed_message(None),
            };
        }
        if !inner.trusted {
            return ToolStatus {
                state: "blocked".to_string(),
                message: self.restricted_message(None),
            };
        }
        let slot = Arc::new(Mutex::new(None));
        stop_probe(&mut inner);
        inner.probe = Some(slot.clone());
        probe_sdk(&self.workspace, &slot, || drop(inner))
    }

    /// Discovers .NET solutions and projects offline in this workspace.
    pub fn discover_targets(&self) -> DotnetWorkspaceTargets {
        let path = self.target.as_deref().unwrap_or(&self.workspace);
        targets::discover_dotnet_targets(path)
    }

    /// Selects a target/configuration/framework combination and resets an
    /// unsupported framework cleanly.
    pub fn select_target(
        &self,
        current: Option<DotnetTargetSelection>,
        target_id: String,
        configuration: DotnetConfiguration,
        framework: Option<String>,
    ) -> DotnetTargetSelectionResult {
        let targets = self.discover_targets();
        targets::select_target_combination(
            &targets,
            current.as_ref(),
            &target_id,
            configuration,
            framework.as_deref(),
        )
    }

    /// Reads and validates launch profiles without launching anything.
    pub fn inspect_launch_profiles(&self, project_path: String) -> DotnetLaunchProfilesReport {
        profiles::inspect_launch_profiles(Path::new(&project_path), Some(&self.workspace))
    }

    /// Resolves which dirty documents would be read from disk by a build/run.
    pub fn resolve_unsaved_inputs(
        &self,
        dirty_documents: Vec<DirtyDocumentInput>,
    ) -> UnsavedResolution {
        let root = self.workspace.to_string_lossy().into_owned();
        unsaved::resolve_unsaved_inputs(&root, &dirty_documents)
    }

    /// Starts an explicit restore for the chosen target. Never starts a build.
    pub fn start_restore(&self, request: DotnetRestoreRequest) -> DotnetOperationStartResult {
        runner::start_restore(self, request)
    }

    /// Starts a build with the captured target selection.
    pub fn start_build(&self, request: DotnetBuildRequest) -> DotnetOperationStartResult {
        runner::start_build(self, request)
    }

    /// Starts a non-debug run session for a runnable project.
    pub fn start_run(&self, request: DotnetRunRequest) -> DotnetOperationStartResult {
        runner::start_run(self, request)
    }

    /// Cancels an operation and its process group.
    pub fn cancel_operation(&self, id: u64) {
        runner::cancel_or_stop_operation(self, id);
    }

    /// Stops a run session gracefully (or cancels a restore/build).
    pub fn stop_operation(&self, id: u64) {
        runner::cancel_or_stop_operation(self, id);
    }

    /// Returns a bounded transcript snapshot for an operation.
    pub fn get_operation_transcript(&self, id: u64) -> Option<OperationTranscriptSnapshot> {
        runner::get_operation_transcript(self, id)
    }

    /// Lists active restore, build, and run operations.
    pub fn list_operations(&self) -> Vec<DotnetOperationSnapshot> {
        runner::list_operations(self)
    }

    /// Lists NuGet package sources resolved offline for this workspace.
    pub fn nuget_list_sources(&self) -> crate::nuget::sources::NugetSourcesReport {
        crate::nuget::sources::list_sources(&self.workspace)
    }

    /// Inspects direct and transitive package references for one project.
    pub fn nuget_inspect_references(
        &self,
        project_path: String,
    ) -> crate::nuget::references::NugetProjectReferencesReport {
        crate::nuget::references::inspect_references(
            Path::new(&project_path),
            Some(&self.workspace),
        )
    }

    /// Previews the exact declaration scope for a package update.
    pub fn nuget_preview_update(
        &self,
        project_path: String,
        package_id: String,
        target_version: String,
        source_key: String,
    ) -> Option<crate::nuget::mutations::NugetUpdatePreview> {
        preview_update(
            Path::new(&project_path),
            Some(&self.workspace),
            &package_id,
            &target_version,
            &source_key,
        )
    }

    /// Starts a single-source NuGet package search.
    pub fn nuget_start_search(
        &self,
        source_key: String,
        query: String,
        include_prerelease: bool,
    ) -> u64 {
        let workspace_path = nuget_path_string(&self.workspace);
        let requested_key = crate::nuget::sources::sanitize_credentials_text(source_key.trim());
        let (id, active) = {
            let mut inner = lock(&self.inner);
            let id = inner.allocate_id();
            if inner.closed || !inner.trusted || !self.valid_workspace() {
                let message = if inner.closed {
                    self.closed_message(Some("nuget search"))
                } else {
                    self.restricted_message(Some("nuget search"))
                };
                (id, Err(message))
            } else {
                let cancel = inner
                    .nuget
                    .register(id, NugetOperationTag::Search, "nuget search");
                (id, Ok(cancel))
            }
        };
        let cancel = match active {
            Ok(cancel) => cancel,
            Err(message) => {
                crate::events::dispatch(NugetSearchEvent {
                    workspace_path,
                    request_id: id,
                    source_key: requested_key,
                    query,
                    outcome: NugetSearchOutcome::Error,
                    packages: Vec::new(),
                    total_hits: 0,
                    sanitized_url: None,
                    message: Some(crate::nuget::sources::sanitize_credentials_text(
                        &message,
                    )),
                });
                return id;
            }
        };
        crate::events::dispatch(NugetSearchEvent {
            workspace_path: workspace_path.clone(),
            request_id: id,
            source_key: requested_key.clone(),
            query: query.clone(),
            outcome: NugetSearchOutcome::Searching,
            packages: Vec::new(),
            total_hits: 0,
            sanitized_url: None,
            message: None,
        });
        let inner = Arc::clone(&self.inner);
        let workspace = self.workspace.clone();
        let thread_key = source_key.clone();
        let thread_query = query.clone();
        let spawn = thread::Builder::new()
            .name(format!("mink-nuget-search-{id}"))
            .spawn(move || {
                let event = perform_search(
                    &workspace,
                    &thread_key,
                    &thread_query,
                    include_prerelease,
                    id,
                    &cancel,
                );
                crate::events::dispatch(event);
                lock(&inner).nuget.finish(id);
            });
        if let Err(error) = spawn {
            lock(&self.inner).nuget.finish(id);
            crate::events::dispatch(NugetSearchEvent {
                workspace_path,
                request_id: id,
                source_key: requested_key.clone(),
                query,
                outcome: NugetSearchOutcome::Error,
                packages: Vec::new(),
                total_hits: 0,
                sanitized_url: None,
                message: Some(crate::nuget::sources::sanitize_credentials_text(
                    &format!("NuGet search could not be started ({error})."),
                )),
            });
        }
        id
    }

    /// Requests cancellation of an in-flight NuGet search.
    pub fn nuget_cancel_search(&self, request_id: u64) {
        lock(&self.inner)
            .nuget
            .cancel(request_id, NugetOperationTag::Search);
    }

    /// Fetches rich metadata and README for one package version from the local
    /// cache or the selected source.
    pub fn nuget_fetch_package_details(
        &self,
        source_key: String,
        package_id: String,
        version: String,
    ) -> u64 {
        let workspace_path = nuget_path_string(&self.workspace);
        let requested_key = crate::nuget::sources::sanitize_credentials_text(source_key.trim());
        let sanitized_package = crate::nuget::sources::sanitize_credentials_text(package_id.trim());
        let sanitized_version = crate::nuget::sources::sanitize_credentials_text(version.trim());
        let (id, active) = {
            let mut inner = lock(&self.inner);
            let id = inner.allocate_id();
            if inner.closed || !inner.trusted || !self.valid_workspace() {
                let message = if inner.closed {
                    self.closed_message(Some("nuget package details"))
                } else {
                    self.restricted_message(Some("nuget package details"))
                };
                (id, Err(message))
            } else {
                let cancel = inner.nuget.register(
                    id,
                    NugetOperationTag::PackageDetails,
                    "nuget package details",
                );
                (id, Ok(cancel))
            }
        };
        let cancel = match active {
            Ok(cancel) => cancel,
            Err(message) => {
                crate::events::dispatch(NugetPackageDetailsEvent {
                    workspace_path,
                    request_id: id,
                    source_key: requested_key,
                    package_id: sanitized_package,
                    version: sanitized_version,
                    metadata: None,
                    error: Some(crate::nuget::sources::sanitize_credentials_text(
                        &message,
                    )),
                });
                return id;
            }
        };
        let inner = Arc::clone(&self.inner);
        let workspace = self.workspace.clone();
        let thread_key = source_key.clone();
        let thread_package = package_id.clone();
        let thread_version = version.clone();
        let spawn = thread::Builder::new()
            .name(format!("mink-nuget-details-{id}"))
            .spawn(move || {
                let event = perform_fetch_package_details(
                    &workspace,
                    &thread_key,
                    &thread_package,
                    &thread_version,
                    id,
                    &cancel,
                );
                crate::events::dispatch(event);
                lock(&inner).nuget.finish(id);
            });
        if let Err(error) = spawn {
            lock(&self.inner).nuget.finish(id);
            crate::events::dispatch(NugetPackageDetailsEvent {
                workspace_path,
                request_id: id,
                source_key: requested_key,
                package_id: sanitized_package,
                version: sanitized_version,
                metadata: None,
                error: Some(crate::nuget::sources::sanitize_credentials_text(
                    &format!("NuGet package details could not be started ({error})."),
                )),
            });
        }
        id
    }

    /// Requests cancellation of an in-flight NuGet package details fetch.
    pub fn nuget_cancel_package_details(&self, request_id: u64) {
        lock(&self.inner)
            .nuget
            .cancel(request_id, NugetOperationTag::PackageDetails);
    }

    /// Starts a manual update check for one project.
    pub fn nuget_start_check_updates(
        &self,
        project_path: String,
        include_prerelease: bool,
        only_source_key: Option<String>,
    ) -> u64 {
        let workspace_path = nuget_path_string(&self.workspace);
        let canonical_project = crate::nuget::canonicalize_best(Path::new(project_path.trim()));
        let project_string = nuget_path_string(&canonical_project);
        let (id, active) = {
            let mut inner = lock(&self.inner);
            let id = inner.allocate_id();
            if inner.closed || !inner.trusted || !self.valid_workspace() {
                let message = if inner.closed {
                    self.closed_message(Some("nuget update check"))
                } else {
                    self.restricted_message(Some("nuget update check"))
                };
                (id, Err(message))
            } else {
                let cancel = inner.nuget.register(
                    id,
                    NugetOperationTag::CheckUpdates,
                    "nuget update check",
                );
                (id, Ok(cancel))
            }
        };
        let cancel = match active {
            Ok(cancel) => cancel,
            Err(message) => {
                crate::events::dispatch(NugetUpdateCheckEvent {
                    workspace_path,
                    request_id: id,
                    project_path: project_string,
                    include_prerelease,
                    state: NugetUpdateCheckState::Failed,
                    checked_feed_count: 0,
                    confirmed_feed_names: Vec::new(),
                    items: Vec::new(),
                    failed_feeds: Vec::new(),
                    message: Some(crate::nuget::sources::sanitize_credentials_text(
                        &message,
                    )),
                });
                return id;
            }
        };
        crate::events::dispatch(NugetUpdateCheckEvent {
            workspace_path: workspace_path.clone(),
            request_id: id,
            project_path: project_string.clone(),
            include_prerelease,
            state: NugetUpdateCheckState::Running,
            checked_feed_count: 0,
            confirmed_feed_names: Vec::new(),
            items: Vec::new(),
            failed_feeds: Vec::new(),
            message: None,
        });
        let inner = Arc::clone(&self.inner);
        let workspace = self.workspace.clone();
        let spawn = thread::Builder::new()
            .name(format!("mink-nuget-update-check-{id}"))
            .spawn(move || {
                let event = perform_update_check(
                    &workspace,
                    Path::new(&project_path),
                    include_prerelease,
                    only_source_key.as_deref(),
                    id,
                    &cancel,
                );
                crate::events::dispatch(event);
                lock(&inner).nuget.finish(id);
            });
        if let Err(error) = spawn {
            lock(&self.inner).nuget.finish(id);
            crate::events::dispatch(NugetUpdateCheckEvent {
                workspace_path,
                request_id: id,
                project_path: project_string,
                include_prerelease,
                state: NugetUpdateCheckState::Failed,
                checked_feed_count: 0,
                confirmed_feed_names: Vec::new(),
                items: Vec::new(),
                failed_feeds: Vec::new(),
                message: Some(crate::nuget::sources::sanitize_credentials_text(
                    &format!("NuGet update check could not be started ({error})."),
                )),
            });
        }
        id
    }

    /// Requests cancellation of an in-flight NuGet update check.
    pub fn nuget_cancel_check_updates(&self, request_id: u64) {
        lock(&self.inner)
            .nuget
            .cancel(request_id, NugetOperationTag::CheckUpdates);
    }

    /// Starts installing one package into a project.
    pub fn nuget_start_install(&self, request: NugetInstallRequest) -> u64 {
        let (id, active) = {
            let mut inner = lock(&self.inner);
            let id = inner.allocate_id();
            if inner.closed || !inner.trusted || !self.valid_workspace() {
                let message = if inner.closed {
                    self.closed_message(Some("nuget install"))
                } else {
                    self.restricted_message(Some("nuget install"))
                };
                (id, Err(message))
            } else {
                let cancel =
                    inner
                        .nuget
                        .register(id, NugetOperationTag::Mutation, "nuget install");
                (id, Ok(cancel))
            }
        };
        let cancel = match active {
            Ok(cancel) => cancel,
            Err(message) => {
                crate::events::dispatch(untrusted_mutation_event(
                    &self.workspace,
                    id,
                    NugetMutationKind::Install,
                    &request.package_id,
                    &request.project_path,
                    Some(&request.source_key),
                    None,
                    Some(&request.version),
                    &message,
                ));
                return id;
            }
        };
        let inner = Arc::clone(&self.inner);
        let workspace = self.workspace.clone();
        let thread_request = request.clone();
        let spawn = thread::Builder::new()
            .name(format!("mink-nuget-install-{id}"))
            .spawn(move || {
                let restore = production_restore_runner();
                let _ = perform_install(
                    &workspace,
                    &thread_request,
                    id,
                    &cancel,
                    restore.as_ref(),
                    &mut |event| {
                        crate::events::dispatch(event);
                    },
                );
                lock(&inner).nuget.finish(id);
            });
        if let Err(error) = spawn {
            lock(&self.inner).nuget.finish(id);
            crate::events::dispatch(mutation_spawn_failure_event(
                &self.workspace,
                id,
                NugetMutationKind::Install,
                &request.package_id,
                &request.project_path,
                Some(&request.source_key),
                Some(&request.version),
                &error,
            ));
        }
        id
    }

    /// Starts updating one package reference to a target version.
    pub fn nuget_start_update(&self, request: NugetUpdateRequest) -> u64 {
        let (id, active) = {
            let mut inner = lock(&self.inner);
            let id = inner.allocate_id();
            if inner.closed || !inner.trusted || !self.valid_workspace() {
                let message = if inner.closed {
                    self.closed_message(Some("nuget update"))
                } else {
                    self.restricted_message(Some("nuget update"))
                };
                (id, Err(message))
            } else {
                let cancel =
                    inner
                        .nuget
                        .register(id, NugetOperationTag::Mutation, "nuget update");
                (id, Ok(cancel))
            }
        };
        let cancel = match active {
            Ok(cancel) => cancel,
            Err(message) => {
                crate::events::dispatch(untrusted_mutation_event(
                    &self.workspace,
                    id,
                    NugetMutationKind::Update,
                    &request.package_id,
                    &request.project_path,
                    Some(&request.source_key),
                    Some(&request.current_version),
                    Some(&request.target_version),
                    &message,
                ));
                return id;
            }
        };
        let inner = Arc::clone(&self.inner);
        let workspace = self.workspace.clone();
        let thread_request = request.clone();
        let spawn = thread::Builder::new()
            .name(format!("mink-nuget-update-{id}"))
            .spawn(move || {
                let restore = production_restore_runner();
                let _ = perform_update(
                    &workspace,
                    &thread_request,
                    id,
                    &cancel,
                    restore.as_ref(),
                    &mut |event| {
                        crate::events::dispatch(event);
                    },
                );
                lock(&inner).nuget.finish(id);
            });
        if let Err(error) = spawn {
            lock(&self.inner).nuget.finish(id);
            crate::events::dispatch(mutation_spawn_failure_event(
                &self.workspace,
                id,
                NugetMutationKind::Update,
                &request.package_id,
                &request.project_path,
                Some(&request.source_key),
                Some(&request.target_version),
                &error,
            ));
        }
        id
    }

    /// Starts updating multiple package references in one reviewed batch.
    pub fn nuget_start_batch_update(&self, request: NugetBatchUpdateRequest) -> u64 {
        let batch_label = format!("{} packages", request.items.len());
        let first = request.items.first();
        let first_project = first
            .map(|item| crate::nuget::canonicalize_best(Path::new(item.project_path.trim())))
            .unwrap_or_else(|| self.workspace.clone());
        let primary_project = if request.items.len() > 1 {
            crate::nuget::path_to_string(&self.workspace)
        } else {
            crate::nuget::path_to_string(&first_project)
        };
        let (id, active) = {
            let mut inner = lock(&self.inner);
            let id = inner.allocate_id();
            if inner.closed || !inner.trusted || !self.valid_workspace() {
                let message = if inner.closed {
                    self.closed_message(Some("nuget update"))
                } else {
                    self.restricted_message(Some("nuget update"))
                };
                (id, Err(message))
            } else {
                let cancel = inner.nuget.register(
                    id,
                    NugetOperationTag::Mutation,
                    "nuget batch update",
                );
                (id, Ok(cancel))
            }
        };
        let cancel = match active {
            Ok(cancel) => cancel,
            Err(message) => {
                crate::events::dispatch(untrusted_mutation_event(
                    &self.workspace,
                    id,
                    NugetMutationKind::Update,
                    &batch_label,
                    &primary_project,
                    first.map(|item| item.source_key.as_str()),
                    first.map(|item| item.current_version.as_str()),
                    first.map(|item| item.target_version.as_str()),
                    &message,
                ));
                return id;
            }
        };
        let inner = Arc::clone(&self.inner);
        let workspace = self.workspace.clone();
        let thread_request = request.clone();
        let spawn = thread::Builder::new()
            .name(format!("mink-nuget-batch-update-{id}"))
            .spawn(move || {
                let restore = production_restore_runner();
                let _ = perform_batch_update(
                    &workspace,
                    &thread_request,
                    id,
                    &cancel,
                    restore.as_ref(),
                    &mut |event| {
                        crate::events::dispatch(event);
                    },
                );
                lock(&inner).nuget.finish(id);
            });
        if let Err(error) = spawn {
            lock(&self.inner).nuget.finish(id);
            crate::events::dispatch(mutation_spawn_failure_event(
                &self.workspace,
                id,
                NugetMutationKind::Update,
                &batch_label,
                &primary_project,
                first.map(|item| item.source_key.as_str()),
                first.map(|item| item.target_version.as_str()),
                &error,
            ));
        }
        id
    }

    /// Starts removing one direct package reference from a project.
    pub fn nuget_start_remove(&self, request: NugetRemoveRequest) -> u64 {
        let (id, active) = {
            let mut inner = lock(&self.inner);
            let id = inner.allocate_id();
            if inner.closed || !inner.trusted || !self.valid_workspace() {
                let message = if inner.closed {
                    self.closed_message(Some("nuget remove"))
                } else {
                    self.restricted_message(Some("nuget remove"))
                };
                (id, Err(message))
            } else {
                let cancel =
                    inner
                        .nuget
                        .register(id, NugetOperationTag::Mutation, "nuget remove");
                (id, Ok(cancel))
            }
        };
        let cancel = match active {
            Ok(cancel) => cancel,
            Err(message) => {
                crate::events::dispatch(untrusted_mutation_event(
                    &self.workspace,
                    id,
                    NugetMutationKind::Remove,
                    &request.package_id,
                    &request.project_path,
                    None,
                    None,
                    None,
                    &message,
                ));
                return id;
            }
        };
        let inner = Arc::clone(&self.inner);
        let workspace = self.workspace.clone();
        let thread_request = request.clone();
        let spawn = thread::Builder::new()
            .name(format!("mink-nuget-remove-{id}"))
            .spawn(move || {
                let restore = production_restore_runner();
                let _ = perform_remove(
                    &workspace,
                    &thread_request,
                    id,
                    &cancel,
                    restore.as_ref(),
                    &mut |event| {
                        crate::events::dispatch(event);
                    },
                );
                lock(&inner).nuget.finish(id);
            });
        if let Err(error) = spawn {
            lock(&self.inner).nuget.finish(id);
            crate::events::dispatch(mutation_spawn_failure_event(
                &self.workspace,
                id,
                NugetMutationKind::Remove,
                &request.package_id,
                &request.project_path,
                None,
                None,
                &error,
            ));
        }
        id
    }

    /// Reads the cached discovery snapshot and outcomes without starting any tool.
    pub fn test_load_cached(&self) -> TestDiscoverySnapshot {
        crate::testing::discovery::load_cached(self)
    }

    /// Returns the current Test Explorer discovery snapshot.
    pub fn test_get_discovery_snapshot(&self) -> TestDiscoverySnapshot {
        crate::testing::discovery::get_discovery_snapshot(self)
    }

    /// Returns the latest outcomes keyed by test id.
    pub fn test_get_latest_results(&self) -> Vec<TestCaseResult> {
        crate::testing::runner::get_latest_results(self)
    }

    /// Starts test discovery for the requested target set.
    pub fn test_start_discovery(
        &self,
        request: TestDiscoveryRequest,
    ) -> TestDiscoveryStartResult {
        crate::testing::discovery::start_discovery(self, request)
    }

    /// Cancels an in-flight discovery and its process group.
    pub fn test_cancel_discovery(&self, discovery_id: u64) {
        crate::testing::discovery::cancel_discovery(self, discovery_id);
    }

    /// Starts a run for one selected test, guarding ambiguous parameterized rows.
    pub fn test_start_single_run(
        &self,
        request: TestRunSingleRequest,
    ) -> TestRunStartResult {
        crate::testing::runner::start_single_run(self, request)
    }

    /// Starts a class, project, method, explicit, or all-targets test group run.
    pub fn test_start_group_run(
        &self,
        request: TestRunGroupRequest,
    ) -> TestRunStartResult {
        crate::testing::runner::start_group_run(self, request)
    }

    /// Reruns only tests whose latest completed outcome failed.
    pub fn test_rerun_failed(
        &self,
        request: TestRerunFailedRequest,
    ) -> TestRunStartResult {
        crate::testing::runner::rerun_failed(self, request)
    }

    /// Cancels an active run and its process group.
    pub fn test_cancel_run(&self, run_id: u64) {
        crate::testing::runner::cancel_run(self, run_id);
    }

    /// Returns the latest snapshot for a test run.
    pub fn test_get_run_snapshot(&self, run_id: u64) -> Option<TestRunSnapshot> {
        crate::testing::runner::get_run_snapshot(self, run_id)
    }

    /// Resolves a discovered test to its source declaration inside its project.
    pub fn test_resolve_declaration(&self, test_id: String) -> TestDeclarationResolution {
        crate::testing::source::resolve_declaration(self, test_id)
    }
}

impl WorkspaceTools {
    pub(crate) fn workspace_dir(&self) -> &Path {
        &self.workspace
    }

    pub(crate) fn inner_arc(&self) -> &Arc<Mutex<Inner>> {
        &self.inner
    }

    fn visits<'a>(
        &self,
        sessions: &'a Sessions,
    ) -> impl Iterator<Item = Arc<Mutex<Inner>>> + use<'a> {
        sessions[&(self.storage_dir.clone(), self.trust_scope().to_owned())]
            .iter()
            .filter_map(Weak::upgrade)
    }

    fn trust_scope(&self) -> &Path {
        self.target.as_deref().unwrap_or(&self.workspace)
    }

    pub(crate) fn valid_workspace(&self) -> bool {
        self.workspace.is_dir()
            && self.target.as_ref().is_none_or(|target| target.is_file())
            && fs::canonicalize(self.trust_scope()).is_ok_and(|path| path == self.trust_scope())
    }

    pub(crate) fn restricted_message(&self, action: Option<&str>) -> String {
        match action {
            Some(action) => format!(
                "Workspace {} is restricted. Grant trust for this workspace before running '{action}'.",
                self.workspace.display()
            ),
            None => format!(
                "Workspace {} is restricted. Grant trust for this workspace before checking developer tools.",
                self.workspace.display()
            ),
        }
    }

    pub(crate) fn closed_message(&self, action: Option<&str>) -> String {
        match action {
            Some(action) => format!(
                "Workspace {} is closed. Reopen it before running '{action}'.",
                self.workspace.display()
            ),
            None => format!(
                "Workspace {} is closed. Reopen it before checking developer tools.",
                self.workspace.display()
            ),
        }
    }

    /// Spawns the process group and its worker threads while the caller holds
    /// the state lock. Any failure here produces no lingering process.
    fn spawn_operation_locked(
        &self,
        inner: &mut Inner,
        id: u64,
        action: &str,
        listener: Arc<dyn ToolListener>,
    ) -> Result<(), String> {
        let child = spawn_dotnet(&self.workspace, self.target.as_deref(), action)
            .map_err(|error| spawn_error_message(&self.workspace, action, &error))?;
        let pgid = child.id() as i32;
        let op = Arc::new(Operation::new(id, action, listener, pgid));

        // Move the child through a slot so a failed thread spawn can still
        // reap and kill it.
        let child_slot = Arc::new(Mutex::new(Some(child)));
        let worker_slot = Arc::clone(&child_slot);
        let worker_op = Arc::clone(&op);
        let worker_inner = Arc::clone(&self.inner);

        let spawned = thread::Builder::new()
            .name(format!("mink-dotnet-{id}"))
            .spawn(move || {
                let child = lock(&worker_slot).take();
                if let Some(child) = child {
                    run_worker(worker_inner, worker_op, child);
                }
            });

        match spawned {
            Ok(_) => {
                inner.ops.insert(id, op);
                Ok(())
            }
            Err(error) => {
                if let Some(mut child) = lock(&child_slot).take() {
                    // Ensure the whole process group is stopped and reaped.
                    notify_process_group(pgid, SIGKILL);
                    let _ = child.kill();
                    let _ = child.wait();
                }
                Err(format!(
                    "Could not start .NET {action} ({error}). Verify your system resources, then retry."
                ))
            }
        }
    }
}

fn nuget_path_string(path: &Path) -> String {
    crate::nuget::path_to_string(path)
}

fn rejected_mutation_event(
    workspace: &Path,
    operation_id: u64,
    kind: NugetMutationKind,
    package_id: &str,
    project_path: &str,
    source_key: Option<&str>,
    prior_version: Option<&str>,
    target_version: Option<&str>,
    summary: &str,
    detail: &str,
) -> NugetMutationEvent {
    let project_hint = crate::nuget::canonicalize_best(Path::new(project_path.trim()));
    let project_name = project_hint
        .file_stem()
        .map(|stem| stem.to_string_lossy().into_owned())
        .unwrap_or_default();
    NugetMutationEvent {
        workspace_path: nuget_path_string(workspace),
        operation_id,
        kind,
        state: NugetMutationState::Failed,
        step: NugetMutationStep::ReadConfig,
        package_id: crate::nuget::sources::sanitize_credentials_text(package_id),
        project_path: nuget_path_string(&project_hint),
        project_name,
        source_key: source_key
            .map(crate::nuget::sources::sanitize_credentials_text),
        prior_version: prior_version
            .map(crate::nuget::sources::sanitize_credentials_text),
        target_version: target_version
            .map(crate::nuget::sources::sanitize_credentials_text),
        declaration_file_name: None,
        file_modified: false,
        verified: false,
        remained_transitive: false,
        remaining_transitive_required_by: None,
        remaining_transitive_chain: Vec::new(),
        summary: crate::nuget::sources::sanitize_credentials_text(summary),
        detail: Some(crate::nuget::sources::sanitize_credentials_text(detail)),
    }
}

#[allow(clippy::too_many_arguments)]
fn untrusted_mutation_event(
    workspace: &Path,
    operation_id: u64,
    kind: NugetMutationKind,
    package_id: &str,
    project_path: &str,
    source_key: Option<&str>,
    prior_version: Option<&str>,
    target_version: Option<&str>,
    message: &str,
) -> NugetMutationEvent {
    rejected_mutation_event(
        workspace,
        operation_id,
        kind,
        package_id,
        project_path,
        source_key,
        prior_version,
        target_version,
        "Workspace trust required",
        message,
    )
}

#[allow(clippy::too_many_arguments)]
fn mutation_spawn_failure_event(
    workspace: &Path,
    operation_id: u64,
    kind: NugetMutationKind,
    package_id: &str,
    project_path: &str,
    source_key: Option<&str>,
    target_version: Option<&str>,
    error: &std::io::Error,
) -> NugetMutationEvent {
    rejected_mutation_event(
        workspace,
        operation_id,
        kind,
        package_id,
        project_path,
        source_key,
        None,
        target_version,
        "NuGet operation could not be started",
        &format!("NuGet operation thread could not be started ({error})."),
    )
}

impl Drop for WorkspaceTools {
    fn drop(&mut self) {
        self.close();
    }
}

// ---------------------------------------------------------------------------
// Operations and event delivery
// ---------------------------------------------------------------------------

struct Operation {
    id: u64,
    action: String,
    listener: Arc<dyn ToolListener>,
    emission: Emission,
    pgid: i32,
    tail: Mutex<OutputTail>,
}

#[derive(Default)]
struct OutputTail {
    stderr: String,
    stdout: String,
}

impl Operation {
    fn new(id: u64, action: &str, listener: Arc<dyn ToolListener>, pgid: i32) -> Self {
        Self {
            id,
            action: action.to_string(),
            listener,
            emission: Emission::new(),
            pgid,
            tail: Mutex::new(OutputTail::default()),
        }
    }

    fn record_output(&self, message: &str, is_stderr: bool) {
        let bounded: String = message.chars().take(MAX_TAIL_CHARS).collect();
        let mut tail = lock(&self.tail);
        if is_stderr {
            tail.stderr = bounded;
        } else {
            tail.stdout = bounded;
        }
    }

    fn failure_detail(&self) -> Option<String> {
        let tail = lock(&self.tail);
        if !tail.stderr.is_empty() {
            Some(tail.stderr.clone())
        } else if !tail.stdout.is_empty() {
            Some(tail.stdout.clone())
        } else {
            None
        }
    }

    fn signal_group(&self, signal: i32) {
        notify_process_group(self.pgid, signal);
    }

    /// Kills the whole process group immediately and waits briefly until the
    /// group is gone so cancellation reports only after children stopped.
    fn terminate_now(&self) {
        if self.pgid <= 0 {
            return;
        }
        notify_process_group(self.pgid, SIGKILL);
        wait_group_gone(self.pgid, GROUP_GONE_TIMEOUT);
    }

    fn emit_cancelled(&self, reason: &str) {
        let message = format!("{} was cancelled{}.", self.action, reason);
        self.emission
            .emit_terminal(&self.listener, self.id, "cancelled", message);
    }
}

struct Emission {
    state: Mutex<EmitState>,
    changed: Condvar,
}

struct EmitState {
    terminal_claimed: bool,
    in_flight: HashMap<ThreadId, usize>,
}

impl Emission {
    fn new() -> Self {
        Self {
            state: Mutex::new(EmitState {
                terminal_claimed: false,
                in_flight: HashMap::new(),
            }),
            changed: Condvar::new(),
        }
    }

    /// Atomically claims the single terminal outcome. Only the winner may
    /// publish success, failure or cancellation.
    fn claim(&self) -> bool {
        let mut state = lock(&self.state);
        if state.terminal_claimed {
            false
        } else {
            state.terminal_claimed = true;
            true
        }
    }

    fn emit_progress(&self, listener: &Arc<dyn ToolListener>, id: u64, message: String) {
        let current = thread::current().id();
        {
            let mut state = lock(&self.state);
            if state.terminal_claimed {
                return;
            }
            *state.in_flight.entry(current).or_insert(0) += 1;
        }
        let _guard = InFlightGuard {
            emission: self,
            thread: current,
        };
        listener.on_tool_event(id, "progress".to_string(), message);
    }

    /// Publishes the already-claimed terminal event, waiting for any progress
    /// callbacks that started before the claim so no event follows it. The
    /// calling thread's own nested callbacks are not awaited (a listener may
    /// synchronously cancel from inside progress).
    fn emit_terminal(
        &self,
        listener: &Arc<dyn ToolListener>,
        id: u64,
        kind: &str,
        message: String,
    ) {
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
                state = match self.changed.wait(state) {
                    Ok(guard) => guard,
                    Err(poisoned) => poisoned.into_inner(),
                };
            }
        }
        listener.on_tool_event(id, kind.to_string(), message);
    }
}

struct InFlightGuard<'a> {
    emission: &'a Emission,
    thread: ThreadId,
}

impl Drop for InFlightGuard<'_> {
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

fn stop_probe(inner: &mut Inner) {
    if let Some(slot) = inner.probe.take()
        && let Some(mut child) = lock(&slot).take()
    {
        notify_process_group(child.id() as i32, SIGKILL);
        let _ = child.kill();
        let _ = child.wait();
    }
}

fn spawn_dotnet(workspace: &Path, target: Option<&Path>, action: &str) -> std::io::Result<Child> {
    let mut command = dotnet(workspace);
    command.arg("build");
    if let Some(target) = target {
        command.arg(target);
    }
    if action == "check" {
        command.arg("-t:Compile");
    }
    // Keep compiler and MSBuild workers in the operation's process group.
    command
        .args(["-nr:false", "-p:UseSharedCompilation=false"])
        .stdin(Stdio::null())
        .stdout(Stdio::piped())
        .stderr(Stdio::piped());

    #[cfg(unix)]
    {
        use std::os::unix::process::CommandExt;
        command.process_group(0);
        // Dispatch workers can mask SIGCHLD. MSBuild needs it to reap the C# compiler.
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

fn spawn_error_message(workspace: &Path, action: &str, error: &std::io::Error) -> String {
    if error.kind() == ErrorKind::NotFound && workspace.is_dir() {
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

fn run_worker(inner: Arc<Mutex<Inner>>, op: Arc<Operation>, mut child: Child) {
    let stdout = child
        .stdout
        .take()
        .map(|pipe| Box::new(pipe) as Box<dyn Read + Send>);
    let stderr = child
        .stderr
        .take()
        .map(|pipe| Box::new(pipe) as Box<dyn Read + Send>);
    let stdout_handle = spawn_stream(Arc::clone(&op), stdout, false);
    let stderr_handle = spawn_stream(Arc::clone(&op), stderr, true);

    let wait_result = child.wait();

    // The leader exited (or was killed). Stop any remaining descendants in
    // this operation's group so inherited pipes close and nothing lingers.
    op.signal_group(SIGKILL);

    if let Some(handle) = stdout_handle {
        let _ = handle.join();
    }
    if let Some(handle) = stderr_handle {
        let _ = handle.join();
    }

    match wait_result {
        Ok(status) if status.success() => {
            if op.emission.claim() {
                op.emission.emit_terminal(
                    &op.listener,
                    op.id,
                    "success",
                    format!(".NET {} completed successfully.", op.action),
                );
            }
        }
        Ok(status) => {
            let reason = describe_exit(status);
            let message = match op.failure_detail() {
                Some(detail) if !detail.is_empty() => {
                    format!(".NET {} failed ({reason}): {detail}", op.action)
                }
                _ => format!(".NET {} failed ({reason}).", op.action),
            };
            if op.emission.claim() {
                op.emission
                    .emit_terminal(&op.listener, op.id, "failure", message);
            }
        }
        Err(error) => {
            if op.emission.claim() {
                op.emission.emit_terminal(
                    &op.listener,
                    op.id,
                    "failure",
                    format!(
                        ".NET {} could not be waited on ({error}). Retry the action.",
                        op.action
                    ),
                );
            }
        }
    }

    lock(&inner).ops.remove(&op.id);
}

fn spawn_stream(
    op: Arc<Operation>,
    pipe: Option<Box<dyn Read + Send>>,
    is_stderr: bool,
) -> Option<JoinHandle<()>> {
    let pipe = pipe?;
    let name = format!(
        "mink-dotnet-{}-{}",
        op.id,
        if is_stderr { "err" } else { "out" }
    );
    thread::Builder::new()
        .name(name)
        .spawn(move || {
            let mut reader = BufReader::new(pipe);
            let mut buffer = Vec::new();
            loop {
                buffer.clear();
                match reader
                    .by_ref()
                    .take(MAX_PROGRESS_BYTES as u64)
                    .read_until(b'\n', &mut buffer)
                {
                    Ok(0) | Err(_) => break,
                    Ok(_) => {
                        let mut slice = buffer.as_slice();
                        if slice.ends_with(b"\n") {
                            slice = &slice[..slice.len() - 1];
                        }
                        if slice.ends_with(b"\r") {
                            slice = &slice[..slice.len() - 1];
                        }
                        if slice.is_empty() {
                            continue;
                        }
                        let text = String::from_utf8_lossy(slice);
                        let trimmed = text.trim_end();
                        if trimmed.is_empty() {
                            continue;
                        }
                        let message = truncate_bytes(trimmed, MAX_PROGRESS_BYTES);
                        op.record_output(&message, is_stderr);
                        op.emission.emit_progress(&op.listener, op.id, message);
                    }
                }
            }
        })
        .ok()
}

fn truncate_bytes(text: &str, max_bytes: usize) -> String {
    if text.len() <= max_bytes {
        return text.to_string();
    }
    let mut end = max_bytes;
    while end > 0 && !text.is_char_boundary(end) {
        end -= 1;
    }
    format!("{}...", &text[..end])
}

fn describe_exit(status: std::process::ExitStatus) -> String {
    #[cfg(unix)]
    {
        use std::os::unix::process::ExitStatusExt;
        if let Some(code) = status.code() {
            return format!("exit code {code}");
        }
        if let Some(signal) = status.signal() {
            return format!("signal {signal}");
        }
    }
    format!("status {status}")
}

// ---------------------------------------------------------------------------
// Process-group signals
// ---------------------------------------------------------------------------

#[cfg(unix)]
pub(crate) const SIGKILL: i32 = libc::SIGKILL;
#[cfg(not(unix))]
pub(crate) const SIGKILL: i32 = 9;

#[cfg(unix)]
pub(crate) fn notify_process_group(pgid: i32, signal: i32) {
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
pub(crate) fn wait_group_gone(pgid: i32, timeout: Duration) {
    if pgid <= 0 {
        return;
    }
    let deadline = Instant::now() + timeout;
    loop {
        let rc = unsafe { libc::kill(-pgid, 0) };
        if rc != 0 {
            let error = std::io::Error::last_os_error().raw_os_error().unwrap_or(0);
            if error == libc::ESRCH {
                return;
            }
        }
        if Instant::now() >= deadline {
            return;
        }
        thread::sleep(Duration::from_millis(2));
    }
}

#[cfg(not(unix))]
fn wait_group_gone(_pgid: i32, _timeout: Duration) {}

// ---------------------------------------------------------------------------
// Canonical workspace paths and persistent trust decisions
// ---------------------------------------------------------------------------

static TRUST_TMP_COUNTER: LazyLock<AtomicU64> = LazyLock::new(|| AtomicU64::new(0));

fn canonical_workspace(path: &str) -> PathBuf {
    fs::canonicalize(path).unwrap_or_default()
}

fn trust_file(storage_dir: &Path) -> PathBuf {
    storage_dir.join(TRUST_FILE_NAME)
}

fn is_persistently_trusted(storage_dir: &Path, workspace: &Path) -> bool {
    read_trusted_paths(&trust_file(storage_dir)).contains(workspace)
}

fn persist_decision(storage_dir: &Path, workspace: &Path, trusted: bool) -> std::io::Result<()> {
    fs::create_dir_all(storage_dir)?;
    let file = trust_file(storage_dir);
    let mut paths = read_trusted_paths(&file);
    if trusted {
        paths.insert(workspace.to_path_buf());
    } else {
        paths.remove(workspace);
    }

    let mut lines: Vec<String> = paths.iter().map(|path| encode_path(path)).collect();
    lines.sort();
    let mut content = lines.join("\n");
    if !content.is_empty() {
        content.push('\n');
    }

    let nanos = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|duration| duration.as_nanos())
        .unwrap_or(0);
    let counter = TRUST_TMP_COUNTER.fetch_add(1, Ordering::Relaxed);
    let tmp = storage_dir.join(format!(
        ".{TRUST_FILE_NAME}.{}.{counter}.{nanos}.tmp",
        std::process::id()
    ));

    let write_result = (|| -> std::io::Result<()> {
        let mut handle = OpenOptions::new().write(true).create_new(true).open(&tmp)?;
        handle.write_all(content.as_bytes())?;
        handle.flush()?;
        Ok(())
    })();
    if let Err(error) = write_result {
        let _ = fs::remove_file(&tmp);
        return Err(error);
    }
    if let Err(error) = fs::rename(&tmp, &file) {
        let _ = fs::remove_file(&tmp);
        return Err(error);
    }
    Ok(())
}

fn read_trusted_paths(file: &Path) -> HashSet<PathBuf> {
    let Ok(content) = fs::read_to_string(file) else {
        return HashSet::new();
    };
    content
        .lines()
        .map(str::trim)
        .filter(|line| !line.is_empty())
        .filter_map(decode_path)
        .collect()
}

fn encode_path(path: &Path) -> String {
    #[cfg(unix)]
    let bytes = {
        use std::os::unix::ffi::OsStrExt;
        path.as_os_str().as_bytes().to_vec()
    };
    #[cfg(not(unix))]
    let bytes = path.to_string_lossy().into_owned().into_bytes();

    let mut encoded = String::with_capacity(bytes.len() * 2);
    for byte in bytes {
        let _ = write!(&mut encoded, "{byte:02x}");
    }
    encoded
}

fn decode_path(line: &str) -> Option<PathBuf> {
    if !line.len().is_multiple_of(2) {
        return None;
    }
    let mut bytes = Vec::with_capacity(line.len() / 2);
    for pair in line.as_bytes().chunks_exact(2) {
        let high = hex_value(pair[0])?;
        let low = hex_value(pair[1])?;
        bytes.push((high << 4) | low);
    }
    #[cfg(unix)]
    {
        use std::os::unix::ffi::OsStringExt;
        Some(PathBuf::from(OsString::from_vec(bytes)))
    }
    #[cfg(not(unix))]
    {
        Some(PathBuf::from(String::from_utf8_lossy(&bytes).into_owned()))
    }
}

fn hex_value(byte: u8) -> Option<u8> {
    match byte {
        b'0'..=b'9' => Some(byte - b'0'),
        b'a'..=b'f' => Some(byte - b'a' + 10),
        b'A'..=b'F' => Some(byte - b'A' + 10),
        _ => None,
    }
}
