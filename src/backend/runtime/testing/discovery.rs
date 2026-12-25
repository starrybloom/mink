//! Multi-target test discovery, offline runner identity, runtime detection,
//! cache loading, automatic discovery gating, and cancellation (#107, #109).

use std::collections::{HashMap, HashSet};
use std::io::{BufRead, BufReader, Read};
use std::path::{Path, PathBuf};
use std::process::Stdio;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex};
use std::thread;
use std::time::{Duration, Instant};

use roxmltree::Document;

use crate::dotnet::targets::{DotnetConfiguration, DotnetTargetKind};
use crate::events::{self, Event};
use crate::tools::{Inner, WorkspaceTools, lock};

use super::model::*;
use super::{
    CachedDiscovery, now_ms, read_cache, record_latest_result, spawn_group, write_cache,
};

const MAX_LIST_BYTES: usize = 4 * 1024 * 1024;
const MAX_LINE_BYTES: usize = 64 * 1024;
const MAX_ERROR_BYTES: usize = 8 * 1024;
const SDK_LIST_TIMEOUT: Duration = Duration::from_secs(5);

pub(crate) struct ActiveDiscovery {
    pub(crate) id: u64,
    pub(crate) cancelled: AtomicBool,
    pub(crate) pgid: Mutex<Option<i32>>,
    pub(crate) target_keys: Vec<String>,
    pub(crate) is_automatic: bool,
}

#[derive(Clone)]
struct ResolvedTarget {
    target_id: String,
    project_path: String,
    project_name: String,
    framework: String,
    runner: TestRunnerKind,
    assembly_name: String,
}

#[derive(Default)]
struct ProjectInfo {
    runner: Option<TestRunnerKind>,
    frameworks: Vec<String>,
    assembly_name: Option<String>,
}

enum CaptureOutcome {
    Success(String),
    Failed(String),
    Cancelled,
}

pub(crate) fn get_discovery_snapshot(tools: &WorkspaceTools) -> TestDiscoverySnapshot {
    lock(tools.inner_arc()).testing.snapshot.clone()
}

pub(crate) fn start_discovery(
    tools: &WorkspaceTools,
    request: TestDiscoveryRequest,
) -> TestDiscoveryStartResult {
    // Check workspace state first: restricted workspaces never read targets or
    // spawn dotnet.
    {
        let inner = lock(tools.inner_arc());
        if let Some(rejection) =
            reject_discovery_reason(tools, &inner, request.is_automatic)
        {
            return TestDiscoveryStartResult {
                started: false,
                discovery_id: 0,
                snapshot: Some(inner.testing.snapshot.clone()),
                rejection_reason: rejection,
            };
        }
    }

    let workspace = tools.workspace_dir().to_path_buf();
    let targets = resolve_targets(&workspace, &request);
    if targets.is_empty() {
        let mut inner = lock(tools.inner_arc());
        if let Some(rejection) =
            reject_discovery_reason(tools, &inner, request.is_automatic)
        {
            return TestDiscoveryStartResult {
                started: false,
                discovery_id: 0,
                snapshot: Some(inner.testing.snapshot.clone()),
                rejection_reason: rejection,
            };
        }
        let _ = &mut inner;
        return TestDiscoveryStartResult {
            started: false,
            discovery_id: 0,
            snapshot: Some(inner.testing.snapshot.clone()),
            rejection_reason: Some(
                "No test projects were found for discovery. Select a test project target."
                    .to_string(),
            ),
        };
    }

    let keys = target_keys(&targets);
    let mut inner = lock(tools.inner_arc());
    if let Some(rejection) = reject_discovery_reason(tools, &inner, request.is_automatic) {
        return TestDiscoveryStartResult {
            started: false,
            discovery_id: 0,
            snapshot: Some(inner.testing.snapshot.clone()),
            rejection_reason: rejection,
        };
    }

    if request.is_automatic {
        if let Some(active) = &inner.testing.active_discovery
            && active.is_automatic
            && active.target_keys == keys
        {
            return TestDiscoveryStartResult {
                started: false,
                discovery_id: active.id,
                snapshot: Some(inner.testing.snapshot.clone()),
                rejection_reason: None,
            };
        }
        if inner.testing.active_discovery.is_none()
            && inner.testing.automatic_keys.as_ref() == Some(&keys)
        {
            return TestDiscoveryStartResult {
                started: false,
                discovery_id: 0,
                snapshot: Some(inner.testing.snapshot.clone()),
                rejection_reason: None,
            };
        }
        if inner.testing.active_discovery.is_some() {
            return TestDiscoveryStartResult {
                started: false,
                discovery_id: 0,
                snapshot: Some(inner.testing.snapshot.clone()),
                rejection_reason: None,
            };
        }
    } else {
        inner.testing.automatic_keys = None;
    }

    let discovery_id = inner.allocate_id();
    let active = Arc::new(ActiveDiscovery {
        id: discovery_id,
        cancelled: AtomicBool::new(false),
        pgid: Mutex::new(None),
        target_keys: keys.clone(),
        is_automatic: request.is_automatic,
    });

    let previous = inner.testing.snapshot.clone();
    let target_statuses: Vec<TestTargetStatus> = targets
        .iter()
        .map(|target| TestTargetStatus {
            project_path: target.project_path.clone(),
            project_name: target.project_name.clone(),
            framework: target.framework.clone(),
            state: TestTargetRefreshState::Pending,
            test_count: previous
                .tests
                .iter()
                .filter(|test| {
                    test.project_path == target.project_path
                        && test.framework == target.framework
                })
                .count() as u32,
            error_message: None,
        })
        .collect();
    let current_project = targets
        .first()
        .map(|target| display_project(&target.project_name, &target.project_path));
    let snapshot = TestDiscoverySnapshot {
        workspace_path: inner.testing.workspace_path.clone(),
        discovery_id,
        state: TestDiscoveryState::Discovering,
        is_stale: false,
        is_unverified_cache: false,
        is_automatic: request.is_automatic,
        completed_targets: 0,
        total_targets: targets.len() as u32,
        executed_count: 0,
        current_project,
        tests: previous.tests,
        last_succeeded_timestamp_ms: previous.last_succeeded_timestamp_ms,
        cached_timestamp_ms: None,
        error_message: None,
        required_runtime: None,
        detected_runtime: None,
        target_statuses,
        cached_results: Vec::new(),
    };
    inner.testing.snapshot = snapshot.clone();
    inner.testing.active_discovery = Some(Arc::clone(&active));
    if request.is_automatic {
        inner.testing.automatic_keys = Some(keys);
    }

    let worker_inner = Arc::clone(tools.inner_arc());
    let worker_workspace = workspace.clone();
    let worker_active = Arc::clone(&active);
    let worker_targets = targets.clone();
    let configuration = request.configuration.clone();
    let spawned = thread::Builder::new()
        .name(format!("mink-test-discovery-{discovery_id}"))
        .spawn(move || {
            run_discovery_worker(
                worker_inner,
                worker_workspace,
                worker_targets,
                configuration,
                worker_active,
            );
        });
    if let Err(error) = spawned {
        inner.testing.active_discovery = None;
        inner.testing.snapshot.state = TestDiscoveryState::FailedStale;
        inner.testing.snapshot.error_message =
            Some(format!("Test discovery could not be started ({error})."));
        inner.testing.snapshot.current_project = None;
        let failed = inner.testing.snapshot.clone();
        drop(inner);
        events::dispatch(Event::TestDiscoveryUpdated(failed));
        return TestDiscoveryStartResult {
            started: false,
            discovery_id,
            snapshot: Some(snapshot),
            rejection_reason: Some("Test discovery could not be started.".to_string()),
        };
    }
    drop(inner);
    events::dispatch(Event::TestDiscoveryUpdated(snapshot.clone()));
    TestDiscoveryStartResult {
        started: true,
        discovery_id,
        snapshot: Some(snapshot),
        rejection_reason: None,
    }
}

fn reject_discovery_reason(
    tools: &WorkspaceTools,
    inner: &Inner,
    is_automatic: bool,
) -> Option<Option<String>> {
    if inner.closed {
        if is_automatic {
            return Some(None);
        }
        return Some(Some(tools.closed_message(Some("test discovery"))));
    }
    if !inner.trusted || !tools.valid_workspace() {
        if is_automatic {
            return Some(None);
        }
        return Some(Some(tools.restricted_message(Some("test discovery"))));
    }
    None
}

fn display_project(project_name: &str, project_path: &str) -> String {
    if project_name.trim().is_empty() {
        project_path.to_string()
    } else {
        project_name.to_string()
    }
}

fn target_keys(targets: &[ResolvedTarget]) -> Vec<String> {
    let mut keys: Vec<String> = targets
        .iter()
        .map(|target| format!("{}|{}", target.target_id, target.framework))
        .collect();
    keys.sort();
    keys.dedup();
    keys
}

fn resolve_targets(workspace: &Path, request: &TestDiscoveryRequest) -> Vec<ResolvedTarget> {
    let mut resolved = Vec::new();
    let mut seen = HashSet::new();
    if request.targets.is_empty() {
        let discovered = crate::dotnet::targets::discover_dotnet_targets(workspace);
        for target in discovered.targets {
            if target.kind != DotnetTargetKind::Project || !target.is_test_project {
                continue;
            }
            let project_path = crate::nuget::path_to_string(&crate::nuget::canonicalize_best(
                Path::new(&target.path),
            ));
            let info = read_project_info(Path::new(&project_path));
            let assembly_name = info.assembly_name.clone().unwrap_or_else(|| {
                Path::new(&project_path)
                    .file_stem()
                    .map(|stem| stem.to_string_lossy().into_owned())
                    .unwrap_or_default()
            });
            let frameworks = if target.frameworks.is_empty() {
                if info.frameworks.is_empty() {
                    vec![String::new()]
                } else {
                    info.frameworks.clone()
                }
            } else {
                target.frameworks.clone()
            };
            for framework in frameworks {
                let key = format!("{}|{}", target.id, framework);
                if !seen.insert(key) {
                    continue;
                }
                resolved.push(ResolvedTarget {
                    target_id: target.id.clone(),
                    project_path: project_path.clone(),
                    project_name: target.name.clone(),
                    framework,
                    runner: info.runner.unwrap_or(TestRunnerKind::Unknown),
                    assembly_name: assembly_name.clone(),
                });
            }
        }
        return resolved;
    }

    for requested in &request.targets {
        let path = requested.project_path.trim();
        if path.is_empty() {
            continue;
        }
        let canonical = crate::nuget::canonicalize_best(Path::new(path));
        let project_path = crate::nuget::path_to_string(&canonical);
        let project_name = if requested.project_name.trim().is_empty() {
            canonical
                .file_stem()
                .map(|stem| stem.to_string_lossy().into_owned())
                .unwrap_or_default()
        } else {
            requested.project_name.trim().to_string()
        };
        let info = read_project_info(&canonical);
        let runner = info.runner.unwrap_or(TestRunnerKind::Unknown);
        let assembly_name = info.assembly_name.clone().unwrap_or_else(|| {
            canonical
                .file_stem()
                .map(|stem| stem.to_string_lossy().into_owned())
                .unwrap_or_default()
        });
        let requested_framework = requested
            .framework
            .as_deref()
            .map(str::trim)
            .filter(|framework| !framework.is_empty());
        let frameworks: Vec<String> = if let Some(framework) = requested_framework {
            vec![framework.to_string()]
        } else if info.frameworks.is_empty() {
            vec![String::new()]
        } else {
            info.frameworks.clone()
        };
        let target_id = if requested.target_id.trim().is_empty() {
            project_path.clone()
        } else {
            requested.target_id.trim().to_string()
        };
        for framework in frameworks {
            let key = format!("{target_id}|{framework}");
            if !seen.insert(key) {
                continue;
            }
            resolved.push(ResolvedTarget {
                target_id: target_id.clone(),
                project_path: project_path.clone(),
                project_name: project_name.clone(),
                framework,
                runner,
                assembly_name: assembly_name.clone(),
            });
        }
    }
    resolved
}

fn read_project_info(project_path: &Path) -> ProjectInfo {
    let Ok(bytes) = crate::nuget::read_bounded(project_path, crate::nuget::MAX_XML_BYTES) else {
        return ProjectInfo::default();
    };
    let Ok(text) = crate::nuget::decode_xml_text(&bytes) else {
        return ProjectInfo::default();
    };
    if crate::nuget::contains_forbidden_xml_decl(&text) {
        return ProjectInfo::default();
    }
    let Ok(document) = Document::parse(&text) else {
        return ProjectInfo::default();
    };
    let mut has_xunit = false;
    let mut has_nunit = false;
    let mut has_mstest = false;
    let mut frameworks = Vec::new();
    let mut seen_frameworks = HashSet::new();
    let mut assembly_name = None;
    for node in document.descendants().filter(|node| node.is_element()) {
        let tag = node.tag_name().name();
        if tag.eq_ignore_ascii_case("PackageReference") {
            let include = node
                .attribute("Include")
                .or_else(|| node.attribute("Update"))
                .unwrap_or("")
                .trim()
                .to_ascii_lowercase();
            if include.starts_with("xunit") {
                has_xunit = true;
            } else if include.starts_with("nunit") || include.contains("nunit") {
                has_nunit = true;
            } else if include.starts_with("mstest")
                || include.contains("mstest")
                || include == "microsoft.visualstudio.testplatform.testframework"
            {
                has_mstest = true;
            }
        } else if tag.eq_ignore_ascii_case("TargetFramework")
            || tag.eq_ignore_ascii_case("TargetFrameworks")
        {
            for value in node.text().unwrap_or("").split(';') {
                let trimmed = value.trim();
                if !trimmed.is_empty()
                    && !trimmed.contains('$')
                    && seen_frameworks.insert(trimmed.to_string())
                {
                    frameworks.push(trimmed.to_string());
                }
            }
        } else if tag.eq_ignore_ascii_case("EnableMSTestRunner")
            && node
                .text()
                .unwrap_or("")
                .trim()
                .eq_ignore_ascii_case("true")
        {
            has_mstest = true;
        } else if tag.eq_ignore_ascii_case("AssemblyName") {
            let value = node.text().unwrap_or("").trim();
            if !value.is_empty() && !value.contains('$') {
                assembly_name = Some(value.to_string());
            }
        }
    }
    let runner = if has_xunit {
        Some(TestRunnerKind::XUnit)
    } else if has_nunit {
        Some(TestRunnerKind::NUnit)
    } else if has_mstest {
        Some(TestRunnerKind::MsTest)
    } else {
        None
    };
    ProjectInfo {
        runner,
        frameworks,
        assembly_name,
    }
}

fn run_discovery_worker(
    inner: Arc<Mutex<Inner>>,
    workspace: PathBuf,
    targets: Vec<ResolvedTarget>,
    configuration: DotnetConfiguration,
    active: Arc<ActiveDiscovery>,
) {
    let sdk = detect_sdks(&workspace, &active);
    if !is_active(&inner, &active) {
        return;
    }
    let total = targets.len();
    let mut failed = false;
    let mut missing = false;
    let mut errors: Vec<String> = Vec::new();
    let mut required_runtime: Option<String> = None;
    let mut detected_runtime = sdk.detected_label();

    for (index, target) in targets.iter().enumerate() {
        if !is_active(&inner, &active) {
            return;
        }
        let next_project = targets
            .get(index + 1)
            .map(|next| display_project(&next.project_name, &next.project_path));

        if let Some((major, minor)) = tfm_requires_sdk(&target.framework) {
            let required_label = format!(".NET SDK {major}.{minor}");
            let compatible = sdk
                .versions
                .iter()
                .any(|version| version.supports(major, minor));
            let runtime_missing =
                (!compatible && !sdk.versions.is_empty()) || sdk.versions.is_empty() && sdk.known_missing;
            if runtime_missing {
                missing = true;
                required_runtime = Some(required_label.clone());
                detected_runtime = sdk.detected_label();
                let message = match sdk.detected_label() {
                    Some(detected) => format!(
                        "{required_label} is required to run {}, but {detected} was detected.",
                        target.project_name
                    ),
                    None => format!(
                        "{required_label} is required to run {}, but no compatible .NET SDK was detected.",
                        target.project_name
                    ),
                };
                errors.push(message.clone());
                let snapshot = update_locked(&inner, &active, |snapshot| {
                    update_target_status(
                        snapshot,
                        target,
                        TestTargetRefreshState::MissingRuntime,
                        Some(message.clone()),
                        Some(&target.framework),
                    );
                    snapshot.completed_targets = (index + 1) as u32;
                    snapshot.current_project = next_project.clone();
                    snapshot.required_runtime = Some(required_label.clone());
                    snapshot.detected_runtime = detected_runtime.clone();
                });
                if let Some(snapshot) = snapshot {
                    events::dispatch(Event::TestDiscoveryUpdated(snapshot));
                }
                continue;
            }
        }

        let fast_no_build = output_assembly_exists(
            &target.project_path,
            configuration.as_str(),
            &target.framework,
            &target.assembly_name,
        );
        let outcome = if fast_no_build {
            let args = list_tests_args(target, &configuration, true);
            match run_capture(&workspace, &args, Some(&active), None) {
                // The compiled assembly can be stale or incomplete; fall back
                // once to a normal build-and-list discovery run.
                CaptureOutcome::Failed(_) => {
                    let fallback = list_tests_args(target, &configuration, false);
                    run_capture(&workspace, &fallback, Some(&active), None)
                }
                other => other,
            }
        } else {
            let args = list_tests_args(target, &configuration, false);
            run_capture(&workspace, &args, Some(&active), None)
        };
        match outcome {
            CaptureOutcome::Cancelled => return,
            CaptureOutcome::Failed(error) => {
                failed = true;
                errors.push(format!(
                    "{} ({}): {error}",
                    target.project_name,
                    framework_label(&target.framework)
                ));
                let snapshot = update_locked(&inner, &active, |snapshot| {
                    update_target_status(
                        snapshot,
                        target,
                        TestTargetRefreshState::NotRefreshed,
                        Some(error.clone()),
                        Some(&target.framework),
                    );
                    snapshot.completed_targets = (index + 1) as u32;
                    snapshot.current_project = next_project.clone();
                });
                if let Some(snapshot) = snapshot {
                    events::dispatch(Event::TestDiscoveryUpdated(snapshot));
                }
            }
            CaptureOutcome::Success(stdout) => {
                let discovered = parse_discovered_tests(&stdout, target);
                let timestamp = now_ms();
                let snapshot = update_locked(&inner, &active, |snapshot| {
                    snapshot.tests.retain(|test| {
                        !(test.project_path == target.project_path
                            && test.framework == target.framework)
                    });
                    snapshot.tests.extend(discovered.iter().cloned());
                    update_target_status(
                        snapshot,
                        target,
                        if discovered.is_empty() {
                            TestTargetRefreshState::NoTests
                        } else {
                            TestTargetRefreshState::Refreshed
                        },
                        None,
                        Some(&target.framework),
                    );
                    snapshot.completed_targets = (index + 1) as u32;
                    snapshot.current_project = next_project.clone();
                    snapshot.last_succeeded_timestamp_ms = Some(timestamp);
                });
                if let Some(snapshot) = snapshot {
                    {
                        let locked = lock(&inner);
                        write_cache(&locked.testing);
                    }
                    events::dispatch(Event::TestDiscoveryUpdated(snapshot));
                }
            }
        }
    }
    if !is_active(&inner, &active) {
        return;
    }

    let mut inner_guard = lock(&inner);
    let Some(current) = &inner_guard.testing.active_discovery else {
        return;
    };
    if !Arc::ptr_eq(current, &active) || active.cancelled.load(Ordering::SeqCst) {
        return;
    }
    inner_guard.testing.active_discovery = None;
    inner_guard.testing.snapshot.discovery_id = active.id;
    inner_guard.testing.snapshot.completed_targets = total as u32;
    inner_guard.testing.snapshot.total_targets = total as u32;
    inner_guard.testing.snapshot.current_project = None;
    inner_guard.testing.snapshot.executed_count = 0;
    inner_guard.testing.snapshot.is_automatic = active.is_automatic;
    inner_guard.testing.snapshot.is_unverified_cache = false;
    inner_guard.testing.snapshot.cached_timestamp_ms = None;
    inner_guard.testing.snapshot.cached_results = Vec::new();
    inner_guard.testing.snapshot.error_message = if errors.is_empty() {
        None
    } else {
        Some(errors.join(" "))
    };
    inner_guard.testing.snapshot.required_runtime = required_runtime;
    inner_guard.testing.snapshot.detected_runtime = if missing {
        detected_runtime.take()
    } else {
        None
    };
    inner_guard.testing.snapshot.is_stale = failed || missing;
    inner_guard.testing.snapshot.state = if missing {
        TestDiscoveryState::MissingRuntime
    } else if failed {
        TestDiscoveryState::FailedStale
    } else if inner_guard.testing.snapshot.tests.is_empty() {
        TestDiscoveryState::NoTests
    } else {
        TestDiscoveryState::Ready
    };
    let final_snapshot = inner_guard.testing.snapshot.clone();
    write_cache(&inner_guard.testing);
    drop(inner_guard);
    events::dispatch(Event::TestDiscoveryUpdated(final_snapshot));
}

fn is_active(inner: &Arc<Mutex<Inner>>, active: &Arc<ActiveDiscovery>) -> bool {
    if active.cancelled.load(Ordering::SeqCst) {
        return false;
    }
    let guard = lock(inner);
    guard
        .testing
        .active_discovery
        .as_ref()
        .is_some_and(|current| Arc::ptr_eq(current, active))
}

fn update_locked(
    inner: &Arc<Mutex<Inner>>,
    active: &Arc<ActiveDiscovery>,
    mutate: impl FnOnce(&mut TestDiscoverySnapshot),
) -> Option<TestDiscoverySnapshot> {
    let mut guard = lock(inner);
    if active.cancelled.load(Ordering::SeqCst) {
        return None;
    }
    let current = guard.testing.active_discovery.as_ref()?;
    if !Arc::ptr_eq(current, active) {
        return None;
    }
    {
        let snapshot = &mut guard.testing.snapshot;
        snapshot.discovery_id = active.id;
        mutate(snapshot);
    }
    Some(guard.testing.snapshot.clone())
}

fn update_target_status(
    snapshot: &mut TestDiscoverySnapshot,
    target: &ResolvedTarget,
    state: TestTargetRefreshState,
    error_message: Option<String>,
    framework_override: Option<&str>,
) {
    let framework = framework_override.unwrap_or(&target.framework);
    let count = snapshot
        .tests
        .iter()
        .filter(|test| {
            test.project_path == target.project_path && test.framework == framework
        })
        .count() as u32;
    if let Some(status) = snapshot.target_statuses.iter_mut().find(|status| {
        status.project_path == target.project_path && status.framework == framework
    }) {
        status.state = state;
        status.test_count = count;
        status.error_message = error_message;
    } else {
        snapshot.target_statuses.push(TestTargetStatus {
            project_path: target.project_path.clone(),
            project_name: target.project_name.clone(),
            framework: target.framework.clone(),
            state,
            test_count: count,
            error_message,
        });
    }
}

fn framework_label(framework: &str) -> &str {
    if framework.is_empty() {
        "default"
    } else {
        framework
    }
}

fn list_tests_args(
    target: &ResolvedTarget,
    configuration: &DotnetConfiguration,
    no_build: bool,
) -> Vec<String> {
    let mut args = vec![
        "test".to_string(),
        target.project_path.clone(),
        "--list-tests".to_string(),
        "--configuration".to_string(),
        configuration.as_str().to_string(),
    ];
    if no_build {
        args.push("--no-build".to_string());
    }
    if !target.framework.is_empty() {
        args.push("--framework".to_string());
        args.push(target.framework.clone());
    }
    args
}

fn output_assembly_exists(
    project_path: &str,
    configuration: &str,
    framework: &str,
    assembly_name: &str,
) -> bool {
    if assembly_name.trim().is_empty() {
        return false;
    }
    let project = Path::new(project_path);
    let Some(directory) = project.parent() else {
        return false;
    };
    let configuration_dir = directory.join("bin").join(configuration);
    let file_name = format!("{assembly_name}.dll");
    if !framework.trim().is_empty() {
        return configuration_dir.join(framework).join(file_name).is_file();
    }
    let Ok(entries) = std::fs::read_dir(&configuration_dir) else {
        return false;
    };
    entries
        .flatten()
        .any(|entry| entry.path().join(&file_name).is_file())
}

pub(crate) fn cancel_discovery(tools: &WorkspaceTools, discovery_id: u64) {
    let (pgid, snapshot) = {
        let mut inner = lock(tools.inner_arc());
        let matches = inner
            .testing
            .active_discovery
            .as_ref()
            .is_some_and(|active| active.id == discovery_id);
        if !matches {
            return;
        }
        let Some(active) = inner.testing.active_discovery.take() else {
            return;
        };
        active.cancelled.store(true, Ordering::SeqCst);
        let pgid = *lock(&active.pgid);
        let snapshot = &mut inner.testing.snapshot;
        if snapshot.state == TestDiscoveryState::Discovering {
            snapshot.state = TestDiscoveryState::Cancelled;
        }
        snapshot.error_message = Some("Test discovery was cancelled.".to_string());
        snapshot.current_project = None;
        snapshot.is_stale = !snapshot.tests.is_empty();
        for status in &mut snapshot.target_statuses {
            if status.state == TestTargetRefreshState::Pending {
                status.state = TestTargetRefreshState::NotRefreshed;
            }
        }
        (pgid, snapshot.clone())
    };
    if let Some(pgid) = pgid {
        crate::tools::notify_process_group(pgid, crate::tools::SIGKILL);
        crate::tools::wait_group_gone(pgid, Duration::from_millis(300));
    }
    events::dispatch(Event::TestDiscoveryUpdated(snapshot));
}

pub(crate) fn load_cached(tools: &WorkspaceTools) -> TestDiscoverySnapshot {
    let (snapshot, loaded_event) = {
        let mut inner = lock(tools.inner_arc());
        let trusted = inner.trusted && !inner.closed;
        let cached = read_cache(&inner.testing);
        let event = if let Some(cached) = cached {
            let snapshot = cached_snapshot(
                &inner.testing.workspace_path,
                cached,
                trusted,
            );
            if inner.testing.active_discovery.is_none() {
                inner.testing.snapshot = snapshot.clone();
            }
            for result in &snapshot.cached_results {
                record_latest_result(&mut inner.testing, result.clone());
            }
            Some(snapshot)
        } else {
            None
        };
        let snapshot = if let Some(snapshot) = event.clone() {
            snapshot
        } else {
            let mut empty = inner.testing.snapshot.clone();
            if !trusted {
                empty.state = TestDiscoveryState::RestrictedCached;
            }
            empty.is_unverified_cache = false;
            empty.cached_timestamp_ms = None;
            empty.cached_results = Vec::new();
            empty
        };
        (snapshot, event)
    };
    if let Some(snapshot) = loaded_event {
        events::dispatch(Event::TestDiscoveryUpdated(snapshot));
    }
    snapshot
}

fn cached_snapshot(
    workspace_path: &str,
    cached: CachedDiscovery,
    trusted: bool,
) -> TestDiscoverySnapshot {
    let total_targets = cached.target_statuses.len() as u32;
    let completed_targets = cached
        .target_statuses
        .iter()
        .filter(|status| {
            matches!(
                status.state,
                TestTargetRefreshState::Refreshed | TestTargetRefreshState::NoTests
            )
        })
        .count() as u32;
    TestDiscoverySnapshot {
        workspace_path: workspace_path.to_string(),
        discovery_id: 0,
        state: if trusted {
            TestDiscoveryState::Ready
        } else {
            TestDiscoveryState::RestrictedCached
        },
        is_stale: false,
        is_unverified_cache: true,
        is_automatic: false,
        completed_targets,
        total_targets,
        executed_count: 0,
        current_project: None,
        tests: cached.tests,
        last_succeeded_timestamp_ms: cached.last_succeeded_timestamp_ms,
        cached_timestamp_ms: Some(cached.timestamp_ms),
        error_message: None,
        required_runtime: None,
        detected_runtime: None,
        target_statuses: cached.target_statuses,
        cached_results: cached.results,
    }
}

pub(crate) fn shutdown_locked(
    inner: &mut Inner,
    reason_suffix: &str,
) -> (Vec<i32>, Vec<Event>, Vec<String>) {
    let Some(active) = inner.testing.active_discovery.take() else {
        return (Vec::new(), Vec::new(), Vec::new());
    };
    active.cancelled.store(true, Ordering::SeqCst);
    let pgid = *lock(&active.pgid);
    let snapshot = &mut inner.testing.snapshot;
    if snapshot.state == TestDiscoveryState::Discovering {
        snapshot.state = TestDiscoveryState::Cancelled;
    }
    snapshot.error_message = Some(format!("Test discovery was cancelled{reason_suffix}."));
    snapshot.current_project = None;
    snapshot.is_stale = !snapshot.tests.is_empty();
    for status in &mut snapshot.target_statuses {
        if status.state == TestTargetRefreshState::Pending {
            status.state = TestTargetRefreshState::NotRefreshed;
        }
    }
    let snapshot = snapshot.clone();
    let pgids = pgid.into_iter().filter(|id| *id > 0).collect();
    (
        pgids,
        vec![Event::TestDiscoveryUpdated(snapshot)],
        vec!["test discovery".to_string()],
    )
}

fn parse_list_tests_output(stdout: &str) -> Vec<String> {
    let mut lines = stdout.lines();
    let mut after_header = false;
    while let Some(line) = lines.next() {
        if line
            .to_ascii_lowercase()
            .contains("following tests are available")
        {
            after_header = true;
            break;
        }
    }
    let mut raw = Vec::new();
    if after_header {
        for line in lines {
            let trimmed = line.trim();
            if trimmed.is_empty() || is_log_marker(trimmed) {
                continue;
            }
            if trimmed.starts_with("The following") {
                continue;
            }
            if trimmed.contains(char::is_whitespace) && !trimmed.contains('(') {
                continue;
            }
            raw.push(trimmed.to_string());
        }
    } else {
        for line in stdout.lines() {
            let trimmed = line.trim();
            if trimmed.is_empty() || is_log_marker(trimmed) {
                continue;
            }
            if looks_like_test_name(trimmed) {
                raw.push(trimmed.to_string());
            }
        }
    }
    raw
}

fn is_log_marker(line: &str) -> bool {
    let lower = line.to_ascii_lowercase();
    const MARKERS: &[&str] = &[
        "build succeeded",
        "build failed",
        "build started",
        "determining projects",
        "restored ",
        "restore complete",
        "msbuild version",
        "vstest version",
        "test run for ",
        "starting test execution",
        "a total of ",
        "results file:",
        "time elapsed",
        "total tests:",
        "passed!",
        "failed!",
        "test execution time",
        "test run successful",
        "test run failed",
        "no test matches",
        "no test is available",
        "the following tests are available",
        "warning ",
        "error ",
        "copyright ",
        "microsoft (r)",
    ];
    MARKERS.iter().any(|marker| lower.starts_with(marker))
}

fn looks_like_test_name(line: &str) -> bool {
    if line.starts_with('[') || line.starts_with("at ") {
        return false;
    }
    let base = line.split('(').next().unwrap_or(line).trim_end();
    if base.is_empty() || base.contains(char::is_whitespace) {
        return false;
    }
    if base.starts_with('/') || base.starts_with('\\') || base.starts_with('-') {
        return false;
    }
    if base.starts_with("http://") || base.starts_with("https://") {
        return false;
    }
    if base.contains(':') && !base.contains('.') {
        return false;
    }
    base.contains('.') || base.contains('(')
}

fn parse_discovered_tests(stdout: &str, target: &ResolvedTarget) -> Vec<TestCaseIdentity> {
    let raw = parse_list_tests_output(stdout);
    let mut base_counts: HashMap<String, usize> = HashMap::new();
    for display in &raw {
        let base = display
            .split('(')
            .next()
            .unwrap_or(display)
            .trim_end()
            .to_string();
        *base_counts.entry(base).or_insert(0) += 1;
    }
    let mut seen = HashSet::new();
    let mut tests = Vec::with_capacity(raw.len());
    for display_name in raw {
        let base = display_name
            .split('(')
            .next()
            .unwrap_or(&display_name)
            .trim_end()
            .to_string();
        let fully_qualified_name = if base.is_empty() {
            display_name.clone()
        } else {
            base
        };
        let (class_name, method_name) = match fully_qualified_name.rsplit_once('.') {
            Some((class_name, method_name)) => {
                (class_name.to_string(), method_name.to_string())
            }
            None => (String::new(), fully_qualified_name.clone()),
        };
        let is_parameterized = display_name.contains('(')
            || base_counts
                .get(&fully_qualified_name)
                .copied()
                .unwrap_or(0)
                > 1;
        let id = TestCaseIdentity::canonical_id(
            &target.project_path,
            &target.framework,
            target.runner,
            &fully_qualified_name,
            &display_name,
        );
        if !seen.insert(id.clone()) {
            continue;
        }
        tests.push(TestCaseIdentity {
            id,
            project_path: target.project_path.clone(),
            project_name: target.project_name.clone(),
            framework: target.framework.clone(),
            runner: target.runner,
            fully_qualified_name: fully_qualified_name.clone(),
            display_name,
            is_parameterized,
            method_name: method_name.clone(),
            class_name: class_name.clone(),
            parameter_group_key: TestCaseIdentity::canonical_parameter_group(
                &target.project_path,
                &target.framework,
                &class_name,
                &method_name,
            ),
            source_file: None,
            source_line: None,
        });
    }
    tests
}

// ---------------------------------------------------------------------------
// SDK/runtime detection
// ---------------------------------------------------------------------------

#[derive(Clone)]
struct SdkVersion {
    major: u32,
    minor: u32,
    patch: u32,
    raw: String,
}

impl SdkVersion {
    fn supports(&self, major: u32, minor: u32) -> bool {
        self.major > major || (self.major == major && self.minor >= minor)
    }
}

struct SdkDetection {
    versions: Vec<SdkVersion>,
    known_missing: bool,
}

impl SdkDetection {
    fn detected_label(&self) -> Option<String> {
        let best = self.versions.iter().max_by_key(|version| {
            (version.major, version.minor, version.patch)
        })?;
        Some(format!(".NET SDK {}", best.raw))
    }
}

fn detect_sdks(workspace: &Path, active: &Arc<ActiveDiscovery>) -> SdkDetection {
    let mut versions = Vec::new();
    let mut known_missing = false;
    match run_capture(
        workspace,
        &["--list-sdks".to_string()],
        Some(active),
        Some(SDK_LIST_TIMEOUT),
    ) {
        CaptureOutcome::Success(stdout) | CaptureOutcome::Failed(stdout) => {
            for line in stdout.lines() {
                let Some(token) = line.split_whitespace().next() else {
                    continue;
                };
                if let Some(version) = parse_sdk_version(token) {
                    versions.push(version);
                }
            }
        }
        CaptureOutcome::Cancelled => {}
    }
    if versions.is_empty() && !active.cancelled.load(Ordering::SeqCst) {
        let slot = Mutex::new(None);
        let status = crate::capability::probe_sdk(workspace, &slot, || {});
        match status.state.as_str() {
            crate::capability::STATE_MISSING | crate::capability::STATE_INCOMPATIBLE => {
                known_missing = true;
            }
            crate::capability::STATE_AVAILABLE => {
                if let Some(version) = probe_version(&status.message) {
                    versions.push(version);
                }
            }
            _ => {}
        }
    }
    SdkDetection {
        versions,
        known_missing,
    }
}

fn parse_sdk_version(raw: &str) -> Option<SdkVersion> {
    let trimmed = raw.trim();
    let clean = trimmed
        .split(['-', '+'])
        .next()
        .unwrap_or(trimmed);
    let mut parts = clean.split('.');
    let major = parts.next()?.parse::<u32>().ok()?;
    let minor = parts.next()?.parse::<u32>().ok()?;
    let patch = parts
        .next()
        .and_then(|part| part.parse::<u32>().ok())
        .unwrap_or(0);
    Some(SdkVersion {
        major,
        minor,
        patch,
        raw: trimmed.to_string(),
    })
}

fn probe_version(message: &str) -> Option<SdkVersion> {
    let marker = ".NET SDK ";
    let start = message.find(marker)? + marker.len();
    let rest = &message[start..];
    let end = rest.find(" is available").unwrap_or(rest.len());
    parse_sdk_version(rest[..end].trim())
}

fn tfm_requires_sdk(framework: &str) -> Option<(u32, u32)> {
    let lower = framework.trim().to_ascii_lowercase();
    if lower.is_empty() || lower.starts_with("netstandard") {
        return None;
    }
    let rest = if let Some(rest) = lower.strip_prefix("netcoreapp") {
        rest
    } else if let Some(rest) = lower.strip_prefix("net") {
        if !rest.chars().next().is_some_and(|ch| ch.is_ascii_digit()) {
            return None;
        }
        rest
    } else {
        return None;
    };
    let base = rest.split('-').next()?;
    let (major, minor) = base.split_once('.')?;
    Some((major.parse().ok()?, minor.parse().ok()?))
}

// ---------------------------------------------------------------------------
// Process capture and cancellable list-tests execution
// ---------------------------------------------------------------------------

fn run_capture(
    workspace: &Path,
    args: &[String],
    active: Option<&Arc<ActiveDiscovery>>,
    timeout: Option<Duration>,
) -> CaptureOutcome {
    let mut command = crate::capability::dotnet(workspace);
    command.args(args).stdout(Stdio::piped()).stderr(Stdio::piped());
    let mut child = match spawn_group(&mut command) {
        Ok(child) => child,
        Err(error) => {
            return CaptureOutcome::Failed(format!(
                "{} ({error})",
                crate::capability::INSTALL
            ));
        }
    };
    let pgid = child.id() as i32;
    if let Some(active) = active {
        *lock(&active.pgid) = Some(pgid);
    }
    let cancelled = || active.is_some_and(|active| active.cancelled.load(Ordering::SeqCst));
    if cancelled() {
        crate::tools::notify_process_group(pgid, crate::tools::SIGKILL);
        let _ = child.wait();
        clear_pgid(active, pgid);
        return CaptureOutcome::Cancelled;
    }
    let stdout_pipe = child.stdout.take();
    let stderr_pipe = child.stderr.take();
    let stdout_handle = stdout_pipe.map(|pipe| spawn_reader(pipe, MAX_LIST_BYTES));
    let stderr_handle = stderr_pipe.map(|pipe| spawn_reader(pipe, MAX_ERROR_BYTES));
    let deadline = timeout.map(|duration| Instant::now() + duration);
    let mut timed_out = false;
    let status = loop {
        if cancelled() {
            crate::tools::notify_process_group(pgid, crate::tools::SIGKILL);
        }
        match child.try_wait() {
            Ok(Some(status)) => break Some(status),
            Ok(None) => {
                if deadline.is_some_and(|deadline| Instant::now() >= deadline) {
                    timed_out = true;
                    crate::tools::notify_process_group(pgid, crate::tools::SIGKILL);
                    let _ = child.kill();
                    let _ = child.wait();
                    break None;
                }
                thread::sleep(Duration::from_millis(5));
            }
            Err(_) => {
                let _ = child.kill();
                let _ = child.wait();
                break None;
            }
        }
    };
    crate::tools::notify_process_group(pgid, crate::tools::SIGKILL);
    clear_pgid(active, pgid);
    let stdout = stdout_handle
        .and_then(|handle| handle.join().ok())
        .unwrap_or_default();
    let stderr = stderr_handle
        .and_then(|handle| handle.join().ok())
        .unwrap_or_default();
    if cancelled() {
        return CaptureOutcome::Cancelled;
    }
    if timed_out {
        return CaptureOutcome::Failed(format!(
            "{} timed out after {} seconds",
            args.first().map(String::as_str).unwrap_or("dotnet"),
            timeout.map(|duration| duration.as_secs()).unwrap_or(0)
        ));
    }
    let Some(status) = status else {
        return CaptureOutcome::Failed("process could not be waited on".to_string());
    };
    if status.success() {
        CaptureOutcome::Success(stdout)
    } else {
        let detail = first_error_line(&stderr)
            .or_else(|| first_error_line(&stdout))
            .unwrap_or_else(|| format!("exit status {status}"));
        CaptureOutcome::Failed(format!("failed ({detail})"))
    }
}

fn clear_pgid(active: Option<&Arc<ActiveDiscovery>>, pgid: i32) {
    if let Some(active) = active {
        let mut slot = lock(&active.pgid);
        if *slot == Some(pgid) {
            *slot = None;
        }
    }
}

fn spawn_reader(
    pipe: impl Read + Send + 'static,
    limit: usize,
) -> thread::JoinHandle<String> {
    thread::spawn(move || {
        let mut reader = BufReader::new(pipe);
        let mut output = String::new();
        let mut buffer = Vec::new();
        loop {
            buffer.clear();
            match reader
                .by_ref()
                .take(MAX_LINE_BYTES as u64)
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
                    let text = String::from_utf8_lossy(slice);
                    if output.len() + text.len() + 1 > limit {
                        continue;
                    }
                    output.push_str(&text);
                    output.push('\n');
                }
            }
        }
        output
    })
}

fn first_error_line(text: &str) -> Option<String> {
    let line = text
        .lines()
        .map(str::trim)
        .filter(|line| !line.is_empty())
        .find(|line| {
            let lower = line.to_ascii_lowercase();
            lower.contains("error") || lower.contains("failed") || lower.contains("no test")
        })
        .or_else(|| text.lines().map(str::trim).find(|line| !line.is_empty()))?;
    let bounded: String = line.chars().take(400).collect();
    Some(bounded)
}

