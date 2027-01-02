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
use crate::debug::model::*;
use crate::debug::{ApplicationInputResult, ApplicationInputStatus};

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

    // -----------------------------------------------------------------------
    // Debugger (#115–#126, #242, #248, #250–#252, #259, #490, #819, #821–#824)
    // -----------------------------------------------------------------------

    /// Resolves the bundled (or environment) netcoredbg debugger and Hot
    /// Reload helper directories without starting a session.
    pub fn debug_resolve_adapter(
        &self,
        bundled_debugger_dir: Option<String>,
        bundled_hot_reload_dir: Option<String>,
    ) -> DebugAdapterResolution {
        crate::debug::resolver::resolve_debugger(
            bundled_debugger_dir.as_deref().map(Path::new),
            bundled_hot_reload_dir.as_deref().map(Path::new),
        )
    }

    /// Lists local processes available for attach, optionally filtered.
    pub fn debug_list_processes(
        &self,
        dotnet_only: bool,
        search_query: Option<String>,
    ) -> Vec<LocalProcessInfo> {
        crate::debug::processes::list_processes_filtered(
            dotnet_only,
            search_query.as_deref().unwrap_or(""),
            crate::debug::processes::ProcessSort::DotnetFirst,
        )
        .unwrap_or_default()
    }

    /// Launches a .NET project under the debugger.
    pub fn debug_launch(&self, request: DebugLaunchRequest) -> DebugStartResult {
        match self.trusted_debug_state("debug launch") {
            Ok(state) => state.launch(request),
            Err(error) => debug_rejected_start(error),
        }
    }

    /// Attaches the debugger to an already running local .NET process.
    pub fn debug_attach(&self, request: DebugAttachRequest) -> DebugStartResult {
        match self.trusted_debug_state("debug attach") {
            Ok(state) => state.attach(request),
            Err(error) => debug_rejected_start(error),
        }
    }

    /// Restarts a launched debug session using its original launch request.
    pub fn debug_restart(&self, session_id: u64) -> DebugStartResult {
        match self.trusted_debug_state("debug restart") {
            Ok(state) => state.restart(session_id),
            Err(error) => debug_rejected_start(error),
        }
    }

    /// Stops a launched debug session (terminating its debuggee).
    pub fn debug_stop(&self, session_id: u64) {
        let state = lock(&self.inner).debug.clone();
        state.stop(session_id);
    }

    /// Whether the session's target can be sent standard input (#542).
    pub fn debug_application_input(&self, session_id: u64) -> ApplicationInputStatus {
        let state = lock(&self.inner).debug.clone();
        state.application_input(session_id)
    }

    /// Sends one line to one target's standard input. Call off the main thread.
    pub fn debug_send_input(
        &self,
        session_id: u64,
        process_generation: u64,
        line: String,
    ) -> ApplicationInputResult {
        let state = lock(&self.inner).debug.clone();
        state.send_input(session_id, process_generation, &line)
    }

    /// Detaches from an attached debug session without killing its process.
    pub fn debug_detach(&self, session_id: u64) {
        let state = lock(&self.inner).debug.clone();
        state.detach(session_id);
    }

    /// Resumes execution of a paused debug session.
    pub fn debug_continue(&self, session_id: u64) {
        let state = lock(&self.inner).debug.clone();
        let _ = state.sessions.continue_session(session_id);
    }

    /// Requests a pause of a running debug session.
    pub fn debug_pause(&self, session_id: u64) {
        let state = lock(&self.inner).debug.clone();
        let _ = state.sessions.pause_session(session_id);
    }

    /// Steps into the next statement.
    pub fn debug_step_into(&self, session_id: u64) {
        let state = lock(&self.inner).debug.clone();
        if let Err(error) = state.sessions.step_into(session_id) {
            state.report_step_refused(session_id, "Step Into", &error);
        }
    }

    /// Steps over the next statement.
    pub fn debug_step_over(&self, session_id: u64) {
        let state = lock(&self.inner).debug.clone();
        if let Err(error) = state.sessions.step_over(session_id) {
            state.report_step_refused(session_id, "Step Over", &error);
        }
    }

    /// Steps out of the current function.
    pub fn debug_step_out(&self, session_id: u64) {
        let state = lock(&self.inner).debug.clone();
        if let Err(error) = state.sessions.step_out(session_id) {
            state.report_step_refused(session_id, "Step Out", &error);
        }
    }

    /// Resumes execution until the specified source location is reached.
    pub fn debug_run_to_location(
        &self,
        session_id: u64,
        canonical_path: String,
        line: u32,
    ) -> DebugStartResult {
        let state = lock(&self.inner).debug.clone();
        match state.sessions.run_to_location(session_id, &canonical_path, line) {
            Ok(true) => DebugStartResult {
                started: true,
                session_id: Some(session_id),
                error_state: None,
                message: "Running to cursor location.".to_string(),
            },
            Ok(false) => DebugStartResult {
                started: false,
                session_id: Some(session_id),
                error_state: Some("not-paused".to_string()),
                message: "Run to cursor requires a paused debug session.".to_string(),
            },
            Err(message) => DebugStartResult {
                started: false,
                session_id: Some(session_id),
                error_state: Some("failed".to_string()),
                message,
            },
        }
    }

    /// Resumes the frame's thread until execution returns to the selected caller frame.
    pub fn debug_run_to_frame(&self, session_id: u64, frame_id: i64) -> DebugStartResult {
        let state = lock(&self.inner).debug.clone();
        match state.sessions.run_to_frame(session_id, frame_id) {
            Ok(true) => DebugStartResult {
                started: true,
                session_id: Some(session_id),
                error_state: None,
                message: "Running to cursor location.".to_string(),
            },
            Ok(false) => DebugStartResult {
                started: false,
                session_id: Some(session_id),
                error_state: Some("not-paused".to_string()),
                message: "Run to cursor requires a paused debug session.".to_string(),
            },
            Err(message) => DebugStartResult {
                started: false,
                session_id: Some(session_id),
                error_state: Some("failed".to_string()),
                message,
            },
        }
    }

    /// Lists all debug sessions owned by this workspace.
    pub fn debug_list_sessions(&self) -> Vec<DebugSessionSnapshot> {
        lock(&self.inner)
            .debug
            .sessions
            .list_sessions()
    }

    /// Selects the active debug session and returns its snapshot.
    pub fn debug_select_session(&self, session_id: u64) -> Option<DebugSessionSnapshot> {
        lock(&self.inner)
            .debug
            .sessions
            .select_active_session(session_id)
            .ok()
    }

    /// Lists saved source/function breakpoints, optionally filtered by search.
    pub fn debug_list_breakpoints(&self, search: Option<String>) -> Vec<BreakpointRecord> {
        let state = lock(&self.inner).debug.clone();
        let query = search.unwrap_or_default();
        if query.trim().is_empty() {
            state.sessions.list_breakpoints()
        } else {
            state.sessions.search_breakpoints(query.trim())
        }
    }

    /// Toggles a source breakpoint at `path:line`. An editor passes its
    /// `buffer_text` when `line` is a line of that buffer; leave it out for a
    /// line of the running code, such as a call stack frame's.
    #[uniffi::method(default(buffer_text = None))]
    pub fn debug_toggle_source_breakpoint(
        &self,
        path: String,
        line: u32,
        buffer_text: Option<String>,
    ) -> BreakpointUpdateEvent {
        let state = lock(&self.inner).debug.clone();
        let result = state
            .sessions
            .toggle_source_breakpoint_noting(&path, line, |record| {
                if let Some(text) = &buffer_text {
                    state
                        .hot_reload
                        .note_breakpoint(&record.id, &path, Some(text));
                }
            });
        let record = result.into_record();
        debug_breakpoint_update(&state, Some(&record))
    }

    /// Creates or updates a source breakpoint. `buffer_text` is the editor
    /// buffer its line refers to; without it the file on disk is used.
    #[uniffi::method(default(buffer_text = None))]
    pub fn debug_upsert_source_breakpoint(
        &self,
        spec: SourceBreakpointSpec,
        buffer_text: Option<String>,
    ) -> BreakpointUpdateEvent {
        let state = lock(&self.inner).debug.clone();
        let record = state
            .sessions
            .upsert_source_breakpoint_noting(spec, |record| {
                if let Some(path) = record.canonical_path.as_deref() {
                    state
                        .hot_reload
                        .note_breakpoint(&record.id, path, buffer_text.as_deref());
                }
            });
        debug_breakpoint_update(&state, Some(&record))
    }

    /// Creates or updates a function breakpoint.
    pub fn debug_upsert_function_breakpoint(
        &self,
        spec: FunctionBreakpointSpec,
    ) -> BreakpointUpdateEvent {
        let state = lock(&self.inner).debug.clone();
        let record = state.sessions.upsert_function_breakpoint(spec);
        debug_breakpoint_update(&state, Some(&record))
    }

    /// Enables or disables one breakpoint by id.
    pub fn debug_set_breakpoint_enabled(
        &self,
        id: String,
        enabled: bool,
    ) -> BreakpointUpdateEvent {
        let state = lock(&self.inner).debug.clone();
        let record = state.sessions.set_breakpoint_enabled(&id, enabled);
        debug_breakpoint_update(&state, record.as_ref())
    }

    /// Enables or disables every breakpoint.
    pub fn debug_set_all_breakpoints_enabled(&self, enabled: bool) -> BreakpointUpdateEvent {
        let state = lock(&self.inner).debug.clone();
        let _ = state.sessions.set_all_breakpoints_enabled(enabled);
        debug_breakpoint_update(&state, None)
    }

    /// Deletes one breakpoint by id.
    pub fn debug_delete_breakpoint(&self, id: String) -> BreakpointUpdateEvent {
        let state = lock(&self.inner).debug.clone();
        let _ = state.sessions.delete_breakpoint(&id);
        debug_breakpoint_update(&state, None)
    }

    /// Deletes every saved breakpoint.
    pub fn debug_delete_all_breakpoints(&self) -> BreakpointUpdateEvent {
        let state = lock(&self.inner).debug.clone();
        let _ = state.sessions.delete_all_breakpoints();
        debug_breakpoint_update(&state, None)
    }

    /// Lists exception rules, optionally filtered by search.
    pub fn debug_list_exception_rules(&self, search: Option<String>) -> Vec<ExceptionRule> {
        let state = lock(&self.inner).debug.clone();
        state
            .sessions
            .list_exception_rules(search.as_deref().unwrap_or(""))
    }

    /// Reports exception filter capabilities for a session (or no active
    /// session when unspecified). `is_known` stays false while no session is
    /// available or before the adapter has answered initialize.
    pub fn debug_exception_capabilities(
        &self,
        session_id: Option<u64>,
    ) -> ExceptionCapabilities {
        let state = lock(&self.inner).debug.clone();
        let capabilities = session_id
            .and_then(|id| state.sessions.get_session(id))
            .and_then(|session| session.known_capabilities());
        match capabilities {
            Some(capabilities) => {
                crate::tools::lock(&state.exception_settings).compute_capabilities(&capabilities)
            }
            None => ExceptionCapabilities {
                is_known: false,
                supports_thrown: false,
                supports_user_unhandled: false,
                supports_per_type_filters: false,
                explanation: "Exception filter capabilities are not known until the debug adapter has initialized."
                    .to_string(),
            },
        }
    }

    /// Updates one exception rule and pushes changes to live sessions.
    pub fn debug_set_exception_rule(
        &self,
        exception_type: String,
        break_when_thrown: bool,
        break_on_user_unhandled: bool,
    ) -> Vec<ExceptionRule> {
        let state = lock(&self.inner).debug.clone();
        let _ = state.sessions.set_exception_rule(
            &exception_type,
            break_when_thrown,
            break_on_user_unhandled,
        );
        state.sessions.list_exception_rules("")
    }

    /// Adds a custom exception rule, returning the current rules and an
    /// optional validation error when the name is invalid or duplicated.
    pub fn debug_add_custom_exception_rule(
        &self,
        exception_type: String,
    ) -> ExceptionRuleUpdateResult {
        let state = lock(&self.inner).debug.clone();
        let error_message = state
            .sessions
            .add_custom_exception_rule(&exception_type)
            .err();
        let rules = state.sessions.list_exception_rules("");
        ExceptionRuleUpdateResult {
            rules,
            error_message,
        }
    }

    /// Removes a custom exception rule.
    pub fn debug_remove_custom_exception_rule(
        &self,
        exception_type: String,
    ) -> Vec<ExceptionRule> {
        let state = lock(&self.inner).debug.clone();
        let _ = state.sessions.remove_custom_exception_rule(&exception_type);
        state.sessions.list_exception_rules("")
    }

    /// Sets both break flags on every exception rule in one category and
    /// pushes changes to live sessions (#846).
    pub fn debug_set_exception_category(
        &self,
        category: String,
        break_when_thrown: bool,
        break_on_user_unhandled: bool,
    ) -> Vec<ExceptionRule> {
        let state = lock(&self.inner).debug.clone();
        state
            .sessions
            .set_exception_category(&category, break_when_thrown, break_on_user_unhandled)
    }

    /// Restores default exception rules and pushes them to live sessions.
    pub fn debug_restore_default_exception_rules(&self) -> Vec<ExceptionRule> {
        let state = lock(&self.inner).debug.clone();
        state.sessions.restore_default_exception_rules()
    }

    /// Lists threads for a paused stop generation.
    pub fn debug_get_threads(
        &self,
        session_id: u64,
        stop_generation: u64,
    ) -> Vec<DebugThreadInfo> {
        let state = lock(&self.inner).debug.clone();
        let Some(session) = state.sessions.get_session(session_id) else {
            return Vec::new();
        };
        let snapshot = session.snapshot();
        let inspector = crate::debug::SessionDapInspector::new(session);
        crate::debug::inspection::fetch_threads(
            session_id,
            stop_generation,
            snapshot.active_thread_id,
            &inspector,
        )
        .unwrap_or_default()
    }

    /// Fetches the call stack for one thread at a stop generation.
    pub fn debug_get_call_stack(
        &self,
        session_id: u64,
        stop_generation: u64,
        thread_id: i64,
        just_my_code: bool,
        show_external_code: bool,
    ) -> Vec<DebugStackFrame> {
        let state = lock(&self.inner).debug.clone();
        let Some(session) = state.sessions.get_session(session_id) else {
            return Vec::new();
        };
        let inspector = crate::debug::SessionDapInspector::new(session);
        state
            .stop_cache
            .fetch_call_stack(
                session_id,
                stop_generation,
                thread_id,
                Path::new(&state.workspace_path),
                just_my_code,
                show_external_code,
                &inspector,
            )
            .unwrap_or_default()
    }

    /// The line of `buffer_text` that shows `line` of the code session
    /// `session_id` runs, as the debugger numbers it. Returns `line` when the
    /// running source is not known.
    pub fn debug_editor_line(
        &self,
        session_id: u64,
        source_file: String,
        line: u32,
        buffer_text: String,
    ) -> u32 {
        let state = lock(&self.inner).debug.clone();
        state.editor_line(session_id, &source_file, line, &buffer_text)
    }

    /// Fetches locals and autos for one frame. `source_text` is the live open
    /// editor buffer; `None` lets the backend fall back to reading the file.
    pub fn debug_get_variables(
        &self,
        session_id: u64,
        stop_generation: u64,
        frame_id: i64,
        source_file: Option<String>,
        paused_line: Option<u32>,
        source_text: Option<String>,
    ) -> Option<DebugVariablesSnapshot> {
        let state = lock(&self.inner).debug.clone();
        let session = state.sessions.get_session(session_id)?;
        let thread_id = session.snapshot().active_thread_id.unwrap_or(0);
        let inspector = crate::debug::SessionDapInspector::new(session);
        // `paused_line` numbers the running source, which unapplied edits in
        // the buffer do not match (#1090).
        let running = source_file
            .as_deref()
            .and_then(|path| state.running_source(session_id, path));
        let source_text = running.as_deref().or(source_text.as_deref());
        let mut snapshot = state
            .stop_cache
            .load_variables(
                session_id,
                stop_generation,
                thread_id,
                frame_id,
                source_file.as_deref(),
                paused_line.unwrap_or(0),
                source_text,
                &state.change_tracker,
                &inspector,
            )
            .ok()?;
        // Keep the saved historical snapshot aligned with a live-buffer read
        // so live and historical Autos/locals show the same values.
        crate::tools::lock(&state.history_store).update_snapshot_variables(
            session_id,
            stop_generation,
            &snapshot.locals,
            &snapshot.autos,
        );
        crate::debug::inspection::enrich_variables_snapshot(
            session_id,
            stop_generation,
            &mut snapshot,
            &state.virtual_variables,
            &inspector,
        );
        Some(snapshot)
    }

    /// Lazily expands child variables for a variables reference.
    pub fn debug_expand_variable(
        &self,
        session_id: u64,
        stop_generation: u64,
        variables_reference: u64,
        ancestor_refs: Vec<u64>,
    ) -> Vec<DebugVariableNode> {
        let state = lock(&self.inner).debug.clone();
        let Some(session) = state.sessions.get_session(session_id) else {
            return Vec::new();
        };
        let inspector = crate::debug::SessionDapInspector::new(session);
        crate::debug::inspection::expand_variable_children_enriched(
            session_id,
            stop_generation,
            variables_reference,
            &ancestor_refs,
            &state.change_tracker,
            &state.virtual_variables,
            &inspector,
        )
        .unwrap_or_else(|error| {
            vec![crate::debug::inspection::expansion_error_node(variables_reference, error)]
        })
    }

    /// Sets a variable value through DAP `setVariable`, keeping the previous
    /// value on rejection and reporting the error on the returned node.
    pub fn debug_set_variable(
        &self,
        session_id: u64,
        stop_generation: u64,
        frame_id: i64,
        parent_variables_reference: u64,
        name: String,
        value: String,
    ) -> DebugVariableNode {
        let state = lock(&self.inner).debug.clone();
        let error_node = |message: String| DebugVariableNode {
            id: format!("set:{parent_variables_reference}:{name}"),
            name: name.clone(),
            value: String::new(),
            type_name: String::new(),
            evaluate_name: Some(name.clone()),
            variables_reference: 0,
            has_children: false,
            changed: false,
            error_message: Some(message),
            can_set_value: false,
        };
        let Some(session) = state.sessions.get_session(session_id) else {
            return error_node(format!("Debug session {session_id} was not found."));
        };
        let inspector = crate::debug::SessionDapInspector::new(session.clone());
        let effective_parent_ref = if parent_variables_reference == 0 {
            crate::debug::inspection::resolve_top_level_scope_reference(frame_id, &name, &inspector)
                .unwrap_or(0)
        } else {
            state.virtual_variables
                .edit_parent(session_id, stop_generation, parent_variables_reference, &name)
                .unwrap_or(0)
        };
        match crate::debug::inspection::set_variable_value(
            session_id,
            stop_generation,
            effective_parent_ref,
            &name,
            &value,
            &inspector,
        ) {
            Ok(node) => {
                state.virtual_variables.invalidate_values(session_id);
                state.stop_cache.invalidate_stop(session_id, stop_generation);
                node
            }
            Err(message) => error_node(message),
        }
    }

    /// Builds the inline exception helper for the current exception stop.
    pub fn debug_get_exception_helper(
        &self,
        session_id: u64,
        stop_generation: u64,
    ) -> Option<ExceptionHelperInfo> {
        let state = lock(&self.inner).debug.clone();
        let session = state.sessions.get_session(session_id)?;
        let snapshot = session.snapshot();
        if snapshot.stage != DebugSessionStage::Paused
            || snapshot.stop_generation != stop_generation
            || snapshot.stop_reason != Some(DebugStopReason::Exception)
        {
            return None;
        }
        let thread_id = snapshot.active_thread_id?;
        let frame_id = snapshot
            .active_frame_id
            .unwrap_or(crate::debug::inspection::NO_FRAME_ID);
        let inspector = crate::debug::SessionDapInspector::new(session);
        crate::debug::inspection::build_exception_helper(
            session_id,
            stop_generation,
            thread_id,
            frame_id,
            snapshot.current_file.as_deref(),
            snapshot.current_line,
            &|exception_type| {
                crate::tools::lock(&state.exception_settings)
                    .is_break_when_thrown_enabled(exception_type)
            },
            &inspector,
        )
        .ok()
    }

    /// Lists saved watches, evaluated against the paused session when present.
    pub fn debug_list_watches(
        &self,
        session_id: Option<u64>,
        stop_generation: Option<u64>,
        frame_id: Option<i64>,
    ) -> Vec<DebugWatchEntry> {
        let state = lock(&self.inner).debug.clone();
        debug_watch_rows(&state, session_id, stop_generation, frame_id)
    }

    /// Adds a watch expression.
    /// Watch edits only change the list; `debug_list_watches` evaluates it.
    pub fn debug_add_watch(&self, expression: String) -> Vec<DebugWatchEntry> {
        let state = lock(&self.inner).debug.clone();
        let _ = state.watch_store.add_watch(&expression);
        state.watch_store.list_watches()
    }

    /// Updates a watch expression.
    pub fn debug_update_watch(&self, id: String, expression: String) -> Vec<DebugWatchEntry> {
        let state = lock(&self.inner).debug.clone();
        let _ = state.watch_store.update_watch(&id, &expression);
        state.watch_store.list_watches()
    }

    /// Removes one watch expression.
    pub fn debug_remove_watch(&self, id: String) -> Vec<DebugWatchEntry> {
        let state = lock(&self.inner).debug.clone();
        let _ = state.watch_store.remove_watch(&id);
        state.watch_store.list_watches()
    }

    /// Clears every watch expression.
    pub fn debug_clear_watches(&self) -> Vec<DebugWatchEntry> {
        let state = lock(&self.inner).debug.clone();
        state.watch_store.clear_watches();
        state.watch_store.list_watches()
    }

    /// Why Make Object ID and Delete Object ID are unavailable (#826).
    pub fn debug_object_id_limitation(&self) -> String {
        crate::debug::format::OBJECT_ID_UNSUPPORTED.to_string()
    }

    /// Evaluates a QuickWatch expression in the active frame.
    pub fn debug_evaluate_quick_watch(
        &self,
        session_id: u64,
        stop_generation: u64,
        frame_id: i64,
        expression: String,
    ) -> DebugEvaluateResult {
        let state = lock(&self.inner).debug.clone();
        let error_result = |message: String| DebugEvaluateResult {
            session_id,
            stop_generation,
            frame_id,
            expression: expression.clone(),
            value: String::new(),
            type_name: String::new(),
            variables_reference: 0,
            has_children: false,
            error_message: Some(message),
        };
        let Some(session) = state.sessions.get_session(session_id) else {
            return error_result(format!("Debug session {session_id} was not found."));
        };
        let inspector = crate::debug::SessionDapInspector::new(session);
        let result = match crate::debug::inspection::evaluate_quick_watch(
            session_id,
            stop_generation,
            frame_id,
            &expression,
            &inspector,
        ) {
            Ok(mut result) => {
                crate::debug::inspection::enrich_evaluate_result(
                    session_id,
                    stop_generation,
                    &mut result,
                    &state.virtual_variables,
                    &inspector,
                );
                result
            }
            Err(message) => error_result(message),
        };
        state.stop_cache.invalidate_stop(session_id, stop_generation);
        result
    }

    /// Evaluates a hover DataTip expression bound to the active stop.
    pub fn debug_evaluate_hover_datatip(
        &self,
        session_id: u64,
        stop_generation: u64,
        frame_id: i64,
        expression: String,
    ) -> Option<DebugEvaluateResult> {
        let state = lock(&self.inner).debug.clone();
        let session = state.sessions.get_session(session_id)?;
        let inspector = crate::debug::SessionDapInspector::new(session);
        let result = crate::debug::inspection::evaluate_hover_datatip(
            session_id,
            stop_generation,
            frame_id,
            &expression,
            &inspector,
        )
        .ok()
        .flatten();
        state.stop_cache.invalidate_stop(session_id, stop_generation);
        let mut result = result?;
        crate::debug::inspection::enrich_evaluate_result(
            session_id,
            stop_generation,
            &mut result,
            &state.virtual_variables,
            &inspector,
        );
        Some(result)
    }

    /// Lists pinned DataTips, refreshing them against the paused session.
    /// `current_file` and `current_method` are the selected frame's source
    /// file and name; a pin is evaluated only when both match.
    #[uniffi::method(default(current_method = None))]
    pub fn debug_list_pinned_datatips(
        &self,
        session_id: Option<u64>,
        stop_generation: Option<u64>,
        frame_id: Option<i64>,
        current_file: Option<String>,
        current_method: Option<String>,
    ) -> Vec<PinnedDataTipRecord> {
        let state = lock(&self.inner).debug.clone();
        let resolved_session = session_id.or_else(|| state.sessions.active_session_id());
        if let (Some(session_id), Some(stop_generation)) =
            (resolved_session, stop_generation)
            && let Some(session) = state.sessions.get_session(session_id)
        {
            let snapshot = session.snapshot();
            let resolved_frame = frame_id
                .or(snapshot.active_frame_id)
                .unwrap_or(crate::debug::inspection::NO_FRAME_ID);
            let inspector = crate::debug::SessionDapInspector::new(session);
            let records = state.pinned_datatips.refresh_pinned_datatips(
                session_id,
                stop_generation,
                resolved_frame,
                current_file.as_deref(),
                current_method.as_deref(),
                // The stop line describes the active frame only.
                snapshot
                    .current_line
                    .filter(|_| snapshot.active_frame_id == Some(resolved_frame)),
                snapshot.stage == DebugSessionStage::Paused,
                &state.change_tracker,
                &inspector,
            );
            state.stop_cache.invalidate_stop(session_id, stop_generation);
            for record in &records {
                state.virtual_variables.remember_format(
                    session_id,
                    stop_generation,
                    &record.expression,
                    record.variables_reference,
                );
            }
            records
        } else if let Some(file) = current_file.as_deref().filter(|file| !file.trim().is_empty()) {
            state.pinned_datatips.list_for_file(file)
        } else {
            state.pinned_datatips.list_all()
        }
    }

    /// Pins a DataTip expression to a source location. `method` is the frame
    /// name, passed only while paused in that file.
    #[uniffi::method(default(method = None))]
    pub fn debug_pin_datatip(
        &self,
        canonical_path: String,
        line: u32,
        expression: String,
        method: Option<String>,
    ) -> Vec<PinnedDataTipRecord> {
        let state = lock(&self.inner).debug.clone();
        let _ = state
            .pinned_datatips
            .pin(&canonical_path, line, &expression, method.as_deref());
        state.pinned_datatips.list_all()
    }

    /// Removes one pinned DataTip.
    pub fn debug_unpin_datatip(&self, id: String) -> Vec<PinnedDataTipRecord> {
        let state = lock(&self.inner).debug.clone();
        let _ = state.pinned_datatips.unpin(&id);
        state.pinned_datatips.list_all()
    }

    /// Removes all pinned DataTips.
    pub fn debug_clear_pinned_datatips(&self) -> Vec<PinnedDataTipRecord> {
        let state = lock(&self.inner).debug.clone();
        state.pinned_datatips.clear_all();
        state.pinned_datatips.list_all()
    }

    /// Updates note, position, or collapsed state for a pinned DataTip.
    pub fn debug_update_pinned_datatip(
        &self,
        id: String,
        note: Option<String>,
        offset_x: Option<f64>,
        offset_y: Option<f64>,
        collapsed: Option<bool>,
    ) -> Vec<PinnedDataTipRecord> {
        let state = lock(&self.inner).debug.clone();
        let current = state
            .pinned_datatips
            .list_all()
            .into_iter()
            .find(|record| record.id == id);
        if let Some(record) = current {
            if let Some(note) = note.as_deref() {
                let _ = state.pinned_datatips.update_note(&id, note);
            }
            if offset_x.is_some() || offset_y.is_some() {
                let _ = state.pinned_datatips.update_position(
                    &id,
                    offset_x.unwrap_or(record.offset_x),
                    offset_y.unwrap_or(record.offset_y),
                );
            }
            if let Some(collapsed) = collapsed {
                let _ = state.pinned_datatips.set_collapsed(&id, collapsed);
            }
        }
        state.pinned_datatips.list_all()
    }

    /// Queries the Debug Console for one session.
    pub fn debug_query_console(
        &self,
        session_id: u64,
        categories: Vec<DebugConsoleCategory>,
        search: Option<String>,
    ) -> Vec<DebugConsoleEntry> {
        let state = lock(&self.inner).debug.clone();
        let entries = crate::tools::lock(&state.console_store).query(
            session_id,
            None,
            search.as_deref(),
        );
        if categories.is_empty() {
            entries
        } else {
            entries
                .into_iter()
                .filter(|entry| categories.contains(&entry.category))
                .collect()
        }
    }

    /// Clears the Debug Console for one session and returns the last cleared
    /// console sequence number (0 for an unknown/empty session).
    pub fn debug_clear_console(&self, session_id: u64) -> u64 {
        let state = lock(&self.inner).debug.clone();
        state.output_batcher.clear_console(session_id)
    }

    /// Evaluates an Immediate Window expression and records console rows.
    pub fn debug_evaluate_immediate(
        &self,
        session_id: u64,
        stop_generation: u64,
        frame_id: i64,
        expression: String,
    ) -> DebugConsoleEntry {
        let state = lock(&self.inner).debug.clone();
        let mut store = crate::tools::lock(&state.console_store);
        let prior_seq = store
            .query(session_id, None, None)
            .into_iter()
            .map(|entry| entry.seq)
            .max()
            .unwrap_or(0);
        let outcome = match state.sessions.get_session(session_id) {
            Some(session) => {
                let inspector = crate::debug::SessionDapInspector::new(session);
                crate::debug::inspection::evaluate_immediate(
                    session_id,
                    stop_generation,
                    frame_id,
                    &expression,
                    &mut store,
                    &inspector,
                )
            }
            None => Err(format!("Debug session {session_id} was not found.")),
        };
        state.stop_cache.invalidate_stop(session_id, stop_generation);
        let appended: Vec<DebugConsoleEntry> = store
            .query(session_id, None, None)
            .into_iter()
            .filter(|entry| entry.seq > prior_seq)
            .collect();
        match outcome {
            Ok(entry) => {
                drop(store);
                state.virtual_variables.remember_format(
                    session_id,
                    stop_generation,
                    &expression,
                    entry.variables_reference,
                );
                state
                    .output_batcher
                    .dispatch_appended_console_entries(session_id, appended);
                entry
            }
            Err(message) => {
                let error_entry = store.append(DebugConsoleEntry {
                    session_id,
                    seq: 0,
                    timestamp_ms: 0,
                    category: DebugConsoleCategory::ReplError,
                    message,
                    variables_reference: 0,
                    has_children: false,
                    type_name: None,
                });
                drop(store);
                let mut entries = appended;
                entries.push(error_entry.clone());
                state
                    .output_batcher
                    .dispatch_appended_console_entries(session_id, entries);
                error_entry
            }
        }
    }

    /// Returns Immediate Window command history for a session.
    pub fn debug_console_history(&self, session_id: u64) -> Vec<String> {
        let state = lock(&self.inner).debug.clone();
        crate::tools::lock(&state.console_store).history(session_id)
    }

    /// Returns historical snapshot navigation state for a session.
    pub fn debug_historical_navigation_state(
        &self,
        session_id: u64,
    ) -> HistoricalNavigationState {
        let state = lock(&self.inner).debug.clone();
        crate::tools::lock(&state.history_store).navigation_state(session_id)
    }

    /// Lists retained historical stop snapshots for a session.
    pub fn debug_list_historical_snapshots(
        &self,
        session_id: u64,
    ) -> Vec<DebugHistoricalSnapshot> {
        let state = lock(&self.inner).debug.clone();
        crate::tools::lock(&state.history_store).list_snapshots(session_id)
    }

    /// Steps to the previous historical snapshot.
    pub fn debug_step_backward(&self, session_id: u64) -> Option<DebugHistoricalSnapshot> {
        let state = lock(&self.inner).debug.clone();
        let (_, snapshot) = crate::tools::lock(&state.history_store).step_backward(session_id);
        snapshot
    }

    /// Steps to the next historical snapshot.
    pub fn debug_step_forward(&self, session_id: u64) -> Option<DebugHistoricalSnapshot> {
        let state = lock(&self.inner).debug.clone();
        let (_, snapshot) = crate::tools::lock(&state.history_store).step_forward(session_id);
        snapshot
    }

    /// Selects a historical snapshot by id.
    pub fn debug_select_historical_snapshot(
        &self,
        session_id: u64,
        snapshot_id: u64,
    ) -> Option<DebugHistoricalSnapshot> {
        let state = lock(&self.inner).debug.clone();
        crate::tools::lock(&state.history_store)
            .select_snapshot_by_id(session_id, snapshot_id)
    }

    /// Returns to live mode from historical navigation.
    pub fn debug_return_to_live(&self, session_id: u64) -> HistoricalNavigationState {
        let state = lock(&self.inner).debug.clone();
        crate::tools::lock(&state.history_store).return_to_live(session_id)
    }

    /// Updates the per-session historical snapshot budget.
    pub fn debug_set_historical_budget(&self, limit: u32) {
        let state = lock(&self.inner).debug.clone();
        let evicted = crate::tools::lock(&state.history_store).set_budget(limit as usize);
        if !evicted.is_empty() {
            let mut timeline = crate::tools::lock(&state.timeline_store);
            for (session_id, snapshot_id) in evicted {
                timeline.clear_snapshot_links(session_id, snapshot_id);
            }
        }
    }

    /// Queries one session's Diagnostic Tools timeline.
    pub fn debug_query_timeline_events(
        &self,
        session_id: u64,
        categories: Vec<DiagnosticEventCategory>,
        search: Option<String>,
        range_start_ms: Option<u64>,
        range_end_ms: Option<u64>,
    ) -> Vec<DiagnosticTimelineEvent> {
        let state = lock(&self.inner).debug.clone();
        let categories = if categories.is_empty() {
            None
        } else {
            Some(categories)
        };
        let range = match (range_start_ms, range_end_ms) {
            (None, None) => None,
            (Some(start), Some(end)) => Some((start, end)),
            (Some(start), None) => Some((start, u64::MAX)),
            (None, Some(end)) => Some((0, end)),
        };
        crate::tools::lock(&state.timeline_store)
            .query(
                session_id,
                categories.as_deref(),
                search.as_deref(),
                range,
            )
            .events
    }

    /// Returns timeline eviction metadata for one session.
    pub fn debug_timeline_eviction_info(
        &self,
        session_id: u64,
    ) -> DebugTimelineEvictionInfo {
        let state = lock(&self.inner).debug.clone();
        let result = crate::tools::lock(&state.timeline_store)
            .query(session_id, None, None, None);
        DebugTimelineEvictionInfo {
            evicted_count: result.evicted_count,
            retained_from_ms: result.retained_from_ms,
            output_retained_from_ms: result.output_retained_from_ms,
            output_evicted_count: result.output_evicted_count,
        }
    }

    /// Returns recorded telemetry samples for a session range.
    pub fn debug_get_telemetry_samples(
        &self,
        session_id: u64,
        range_start_ms: Option<u64>,
        range_end_ms: Option<u64>,
    ) -> Vec<DiagnosticTelemetrySample> {
        let state = lock(&self.inner).debug.clone();
        state.telemetry.samples_in_range(
            session_id,
            range_start_ms.unwrap_or(0),
            range_end_ms.unwrap_or(u64::MAX),
        )
    }

    /// Pauses or resumes diagnostic telemetry recording for a session.
    pub fn debug_set_telemetry_recording(&self, session_id: u64, recording: bool) {
        let state = lock(&self.inner).debug.clone();
        state.telemetry.set_recording_paused(session_id, !recording);
    }

    /// Starts or stops opt-in CPU profiling for a session.
    pub fn debug_set_cpu_profiling(&self, session_id: u64, enabled: bool) -> bool {
        match self.trusted_debug_state("CPU profiling") {
            Ok(state) => state.set_cpu_profiling(session_id, enabled),
            Err(_) => false,
        }
    }

    /// Builds a CPU profile snapshot for a session range.
    pub fn debug_get_cpu_profile(
        &self,
        session_id: u64,
        range_start_ms: Option<u64>,
        range_end_ms: Option<u64>,
        just_my_code: bool,
        show_external_code: bool,
    ) -> CpuProfileSnapshot {
        let state = lock(&self.inner).debug.clone();
        state.profiler.build_snapshot(
            session_id,
            range_start_ms.unwrap_or(0),
            range_end_ms.unwrap_or(u64::MAX),
            just_my_code,
            show_external_code,
            &|_, _| None,
        )
    }

    /// Resolves one CPU profile frame to a verified source definition (#833).
    /// Performs synchronous file/symbol I/O, so callers must invoke it off the
    /// UI/Main thread.
    pub fn debug_resolve_cpu_frame_source(
        &self,
        session_id: u64,
        identity: Option<CpuFrameSourceIdentity>,
        is_external_code: bool,
        is_unresolved: bool,
    ) -> CpuFrameSourceResolution {
        let state = lock(&self.inner).debug.clone();
        state.resolve_cpu_frame_source(
            session_id,
            identity,
            is_external_code,
            is_unresolved,
        )
    }

    /// Returns the current web-debugging browser/HTTPS readiness snapshot for
    /// a session (#825).
    pub fn debug_get_web_launch_state(
        &self,
        session_id: u64,
    ) -> Option<DebugWebLaunchSnapshot> {
        let state = lock(&self.inner).debug.clone();
        state.web_launch_snapshot(session_id)
    }

    /// Re-runs the bounded HTTPS development-certificate check for a session
    /// after manual recovery without modifying trust settings (#825).
    pub fn debug_recheck_web_launch_certificate(
        &self,
        session_id: u64,
    ) -> Option<DebugWebLaunchSnapshot> {
        match self.trusted_debug_state("HTTPS certificate check") {
            Ok(state) => state.recheck_web_launch_certificate(session_id),
            Err(_) => {
                let state = lock(&self.inner).debug.clone();
                state.web_launch_snapshot(session_id)
            }
        }
    }

    /// Captures an on-demand managed heap snapshot for a debug session.
    pub fn debug_take_memory_snapshot(&self, session_id: u64) -> MemorySnapshotSummary {
        match self.trusted_debug_state("memory snapshot") {
            Ok(state) => state.take_memory_snapshot(session_id),
            Err((closed, message)) => MemorySnapshotSummary {
                snapshot_id: 0,
                session_id,
                timestamp_ms: crate::debug::history::now_ms(),
                relative_ms: 0,
                total_objects: 0,
                total_heap_bytes: 0,
                objects_diff: 0,
                heap_bytes_diff: 0,
                status: if closed { "closed" } else { "blocked" }.to_string(),
                error_message: Some(message),
                removed_snapshot_id: None,
            },
        }
    }

    /// Lists captured memory snapshots for a session.
    pub fn debug_list_memory_snapshots(
        &self,
        session_id: u64,
    ) -> Vec<MemorySnapshotSummary> {
        let state = lock(&self.inner).debug.clone();
        state.memory_snapshots.list_snapshots(session_id)
    }

    /// Compares a memory snapshot against an optional baseline.
    pub fn debug_compare_memory_snapshots(
        &self,
        session_id: u64,
        snapshot_id: u64,
        baseline_snapshot_id: Option<u64>,
        search: Option<String>,
        hide_system_types: bool,
    ) -> MemorySnapshotComparison {
        let state = lock(&self.inner).debug.clone();
        state.memory_snapshots.compare_snapshots(
            session_id,
            snapshot_id,
            baseline_snapshot_id,
            search.as_deref(),
            hide_system_types,
        )
    }

    /// Applies Hot Reload source updates to a running launched session.
    ///
    /// `updated_files` carries one entry per changed file where `key` is the
    /// file path and `value` is the full updated file text.
    pub fn debug_apply_hot_reload(
        &self,
        session_id: u64,
        updated_files: Vec<DebugEnvVar>,
    ) -> HotReloadApplyResult {
        match self.trusted_debug_state("Hot Reload") {
            Ok(state) => state.apply_hot_reload(session_id, updated_files),
            Err((_, message)) => HotReloadApplyResult {
                session_id,
                applied: false,
                applied_file_count: 0,
                outcome: HotReloadApplyOutcome::Rejected,
                batch_id: 0,
                modules: Vec::new(),
                summary: message.clone(),
                rude_edits: Vec::new(),
                requires_rebuild_and_restart: false,
                error_message: Some(message),
            },
        }
    }
}

impl WorkspaceTools {
    fn trusted_debug_state(
        &self,
        action: &str,
    ) -> Result<crate::debug::DebugState, (bool, String)> {
        let inner = lock(&self.inner);
        if inner.closed {
            return Err((true, self.closed_message(Some(action))));
        }
        if !inner.trusted || !self.valid_workspace() {
            return Err((false, self.restricted_message(Some(action))));
        }
        Ok(inner.debug.clone())
    }
}

fn debug_rejected_start((closed, message): (bool, String)) -> DebugStartResult {
    DebugStartResult {
        started: false,
        session_id: None,
        error_state: Some(if closed { "closed" } else { "restricted" }.to_string()),
        message,
    }
}

fn debug_breakpoint_update(
    state: &crate::debug::DebugState,
    record: Option<&BreakpointRecord>,
) -> BreakpointUpdateEvent {
    let warning_message = record.and_then(|record| record.validation_error.clone());
    BreakpointUpdateEvent {
        workspace_path: state.workspace_path.clone(),
        session_id: None,
        breakpoints: state.sessions.list_breakpoints(),
        bindings: state.sessions.breakpoint_bindings(),
        warning_message,
    }
}

fn debug_watch_rows(
    state: &crate::debug::DebugState,
    session_id: Option<u64>,
    stop_generation: Option<u64>,
    frame_id: Option<i64>,
) -> Vec<DebugWatchEntry> {
    let resolved_session = session_id.or_else(|| state.sessions.active_session_id());
    if let (Some(session_id), Some(stop_generation)) = (resolved_session, stop_generation)
        && let Some(session) = state.sessions.get_session(session_id)
    {
        let resolved_frame = frame_id
            .or_else(|| session.snapshot().active_frame_id)
            .unwrap_or(crate::debug::inspection::NO_FRAME_ID);
        let inspector = crate::debug::SessionDapInspector::new(session);
        let mut rows = crate::debug::inspection::evaluate_watches(
            session_id,
            stop_generation,
            resolved_frame,
            &state.watch_store,
            &state.change_tracker,
            &inspector,
        );
        for row in rows.iter_mut().take(24) {
            if row.error_message.is_none() && !row.is_stale
                && !state.virtual_variables.remember_format(
                    session_id,
                    stop_generation,
                    &row.expression,
                    row.variables_reference,
                )
                && let Some(summary) = crate::debug::inspection::compute_summary(
                    session_id,
                    stop_generation,
                    &row.value,
                    &row.type_name,
                    row.variables_reference,
                    &state.virtual_variables,
                    &inspector,
                )
            {
                row.value = summary;
            }
        }
        if !rows.is_empty() {
            state
                .stop_cache
                .invalidate_stop(session_id, stop_generation);
        }
        return rows;
    }
    state.watch_store.list_watches()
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
