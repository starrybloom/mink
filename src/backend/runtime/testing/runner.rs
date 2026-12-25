//! Single-test, group, and rerun-failed execution with parameterized
//! ambiguity guarding, snapshot scoping, streaming console updates, TRX result
//! parsing, cancellation, and monotonic latest-result ordering (#110–#113).

use std::collections::{HashMap, HashSet};
use std::fs;
use std::io::{BufRead, BufReader, Read};
use std::path::{Path, PathBuf};
use std::process::Stdio;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex};
use std::thread;
use std::time::Duration;

use roxmltree::Document;

use crate::dotnet::targets::DotnetConfiguration;
use crate::events::{self, Event};
use crate::tools::{Inner, WorkspaceTools, lock};

use super::model::*;
use super::{
    now_ms, record_latest_result, sorted_latest_results, spawn_group, write_cache,
};

const MAX_CONSOLE_LINE_BYTES: usize = 64 * 1024;
const MAX_STDERR_BYTES: usize = 64 * 1024;
const MAX_TRX_BYTES: u64 = 16 * 1024 * 1024;
const MAX_STACK_FRAMES: usize = 64;

pub(crate) struct RunData {
    pub(crate) terminal: bool,
    pub(crate) snapshot: TestRunSnapshot,
    pub(crate) results: HashMap<String, TestCaseResult>,
}

pub(crate) struct TestingRun {
    pub(crate) id: u64,
    pub(crate) identities: HashMap<String, TestCaseIdentity>,
    pub(crate) order: Vec<String>,
    pub(crate) data: Mutex<RunData>,
    pub(crate) cancelled: AtomicBool,
    pub(crate) pgid: Mutex<Option<i32>>,
}

struct TargetGroup {
    project_path: String,
    framework: String,
    test_ids: Vec<String>,
}

struct ConsoleUpdate {
    name: String,
    outcome: TestOutcomeKind,
    duration_ms: Option<u64>,
}

struct TrxRecord {
    test_name: String,
    class_name: Option<String>,
    method_name: Option<String>,
    outcome: TestOutcomeKind,
    duration_ms: Option<u64>,
    error_message: Option<String>,
    expected: Option<String>,
    actual: Option<String>,
    stdout: Option<String>,
    stderr: Option<String>,
    skip_reason: Option<String>,
    stack_frames: Vec<TestStackFrame>,
}

struct ResultMutation {
    test_id: String,
    outcome: TestOutcomeKind,
    duration_ms: Option<u64>,
    error_message: Option<String>,
    expected: Option<String>,
    actual: Option<String>,
    stdout: Option<String>,
    stderr: Option<String>,
    skip_reason: Option<String>,
    stack_frames: Vec<TestStackFrame>,
}

struct NameIndex {
    ids: Vec<String>,
    by_display: HashMap<String, Vec<String>>,
    by_fqn: HashMap<String, Vec<String>>,
    identities: HashMap<String, TestCaseIdentity>,
}

impl NameIndex {
    fn new(run: &TestingRun, ids: &[String]) -> Self {
        let mut by_display: HashMap<String, Vec<String>> = HashMap::new();
        let mut by_fqn: HashMap<String, Vec<String>> = HashMap::new();
        let mut identities = HashMap::new();
        for id in ids {
            let Some(identity) = run.identities.get(id) else {
                continue;
            };
            identities.insert(id.clone(), identity.clone());
            by_display
                .entry(identity.display_name.clone())
                .or_default()
                .push(id.clone());
            by_fqn
                .entry(identity.fully_qualified_name.clone())
                .or_default()
                .push(id.clone());
        }
        Self {
            ids: ids.to_vec(),
            by_display,
            by_fqn,
            identities,
        }
    }

    fn match_name(&self, raw: &str) -> Option<String> {
        let name = raw.trim();
        if name.is_empty() {
            return None;
        }
        if let Some(list) = self.by_display.get(name)
            && list.len() == 1
        {
            return Some(list[0].clone());
        }
        if let Some(list) = self.by_fqn.get(name)
            && list.len() == 1
        {
            return Some(list[0].clone());
        }
        let suffix = format!(".{name}");
        let mut candidates: Vec<String> = Vec::new();
        for id in &self.ids {
            let Some(identity) = self.identities.get(id) else {
                continue;
            };
            if identity.fully_qualified_name == name
                || identity.display_name == name
                || identity.fully_qualified_name.ends_with(&suffix)
                || identity.display_name.ends_with(&suffix)
            {
                candidates.push(id.clone());
            }
        }
        candidates.sort();
        candidates.dedup();
        if candidates.len() == 1 {
            Some(candidates.remove(0))
        } else {
            None
        }
    }
}

pub(crate) fn get_latest_results(tools: &WorkspaceTools) -> Vec<TestCaseResult> {
    sorted_latest_results(&lock(tools.inner_arc()).testing)
}

pub(crate) fn get_run_snapshot(
    tools: &WorkspaceTools,
    run_id: u64,
) -> Option<TestRunSnapshot> {
    let inner = lock(tools.inner_arc());
    if let Some(snapshot) = inner.testing.run_snapshots.get(&run_id) {
        return Some(snapshot.clone());
    }
    inner
        .testing
        .active_runs
        .get(&run_id)
        .map(|run| lock(&run.data).snapshot.clone())
}

pub(crate) fn start_single_run(
    tools: &WorkspaceTools,
    request: TestRunSingleRequest,
) -> TestRunStartResult {
    let (selected_identity, group_cases) = {
        let inner = lock(tools.inner_arc());
        if let Some(rejection) = run_rejection(tools, &inner) {
            return rejected_run(rejection);
        }
        let Some(identity) = inner
            .testing
            .snapshot
            .tests
            .iter()
            .find(|test| test.id == request.test_id)
            .cloned()
        else {
            return rejected_run(format!(
                "Test {} is no longer in the discovered test list. Refresh Test Explorer and retry.",
                request.test_id
            ));
        };
        let mut group_cases: Vec<TestCaseIdentity> = inner
            .testing
            .snapshot
            .tests
            .iter()
            .filter(|test| test.parameter_group_key == identity.parameter_group_key)
            .cloned()
            .collect();
        group_cases.sort_by(|a, b| a.id.cmp(&b.id));
        (identity, group_cases)
    };

    if selected_identity.is_parameterized
        && group_cases.len() >= 2
        && !request.allow_broadened_parameterized_run
    {
        let matching_test_ids: Vec<String> =
            group_cases.iter().map(|test| test.id.clone()).collect();
        let matching_display_names: Vec<String> = group_cases
            .iter()
            .map(|test| test.display_name.clone())
            .collect();
        return TestRunStartResult {
            started: false,
            run_id: 0,
            snapshot: None,
            rejection_reason: None,
            ambiguity: Some(TestRunAmbiguity {
                selected_test_id: selected_identity.id.clone(),
                selected_display_name: selected_identity.display_name.clone(),
                method_name: selected_identity.method_name.clone(),
                runner: selected_identity.runner,
                matching_test_ids,
                matching_display_names,
                explanation: format!(
                    "{} is a parameterized test with {} discovered cases sharing the method filter. Running only this row would broaden execution to the whole method. Confirm a broadened parameterized run to queue every matching case explicitly.",
                    selected_identity.display_name,
                    group_cases.len()
                ),
            }),
            unavailable_test_ids: Vec::new(),
            unavailable_display_names: Vec::new(),
        };
    }

    let selected = if selected_identity.is_parameterized
        && request.allow_broadened_parameterized_run
        && group_cases.len() >= 2
    {
        group_cases
    } else {
        vec![selected_identity.clone()]
    };
    let (group_kind, label) = if selected.len() > 1 {
        (
            TestRunGroupKind::MethodGroup,
            format!("Method group {}", selected_identity.method_name),
        )
    } else {
        (
            TestRunGroupKind::ExplicitList,
            selected_identity.display_name.clone(),
        )
    };
    start_run_internal(tools, group_kind, label, selected, request.configuration)
}

pub(crate) fn start_group_run(
    tools: &WorkspaceTools,
    request: TestRunGroupRequest,
) -> TestRunStartResult {
    let tests = {
        let inner = lock(tools.inner_arc());
        if let Some(rejection) = run_rejection(tools, &inner) {
            return rejected_run(rejection);
        }
        inner.testing.snapshot.tests.clone()
    };
    let project_filter = request
        .project_path
        .as_deref()
        .map(str::trim)
        .filter(|value| !value.is_empty())
        .map(|value| {
            crate::nuget::path_to_string(&crate::nuget::canonicalize_best(Path::new(value)))
        });
    let framework_filter = request
        .framework
        .as_deref()
        .map(str::trim)
        .filter(|value| !value.is_empty())
        .map(str::to_string);
    let class_filter = request
        .class_name
        .as_deref()
        .map(str::trim)
        .filter(|value| !value.is_empty())
        .map(str::to_string);
    let method_filter = request
        .method_name
        .as_deref()
        .map(str::trim)
        .filter(|value| !value.is_empty())
        .map(str::to_string);
    let id_filter: HashSet<String> = request.test_ids.iter().cloned().collect();

    let in_project = |test: &TestCaseIdentity| {
        project_filter
            .as_deref()
            .is_none_or(|project| test.project_path == project)
    };
    let in_framework = |test: &TestCaseIdentity| {
        framework_filter
            .as_deref()
            .is_none_or(|framework| test.framework == framework)
    };
    let in_class = |test: &TestCaseIdentity| {
        class_filter
            .as_deref()
            .is_none_or(|class| class_matches(&test.class_name, class))
    };

    let selected: Vec<TestCaseIdentity> = match request.kind {
        TestRunGroupKind::ClassGroup => {
            if class_filter.is_none() {
                return rejected_run(
                    "A class test group requires a class name.".to_string(),
                );
            }
            tests
                .into_iter()
                .filter(|test| in_project(test) && in_framework(test) && in_class(test))
                .collect()
        }
        TestRunGroupKind::ProjectGroup => {
            if project_filter.is_none() {
                return rejected_run(
                    "A project test group requires a project path.".to_string(),
                );
            }
            tests
                .into_iter()
                .filter(|test| {
                    in_project(test)
                        && in_framework(test)
                        && in_class(test)
                        && method_filter
                            .as_deref()
                            .is_none_or(|method| test.method_name == method)
                })
                .collect()
        }
        TestRunGroupKind::AllTargets => tests
            .into_iter()
            .filter(|test| in_project(test) && in_framework(test) && in_class(test))
            .collect(),
        TestRunGroupKind::ExplicitList => {
            if id_filter.is_empty() {
                return rejected_run(
                    "An explicit test run requires at least one test id.".to_string(),
                );
            }
            tests
                .into_iter()
                .filter(|test| id_filter.contains(&test.id))
                .collect()
        }
        TestRunGroupKind::MethodGroup => {
            if !id_filter.is_empty() {
                tests
                    .into_iter()
                    .filter(|test| id_filter.contains(&test.id))
                    .collect()
            } else if let Some(method) = method_filter.as_deref() {
                tests
                    .into_iter()
                    .filter(|test| {
                        in_project(test)
                            && in_framework(test)
                            && in_class(test)
                            && test.method_name == method
                    })
                    .collect()
            } else {
                return rejected_run(
                    "A method test group requires a method name or explicit test ids."
                        .to_string(),
                );
            }
        }
    };

    if selected.is_empty()
        && id_filter.is_empty()
        && matches!(
            request.kind,
            TestRunGroupKind::MethodGroup | TestRunGroupKind::ClassGroup
        )
        && let (Some(project), Some(class), Some(method)) = (
            project_filter.as_deref(),
            class_filter.as_deref(),
            method_filter.as_deref(),
        )
    {
        // Syntax-detected tests can be run from the editor before assembly
        // discovery has populated the snapshot. Build one exact identity so
        // the run uses an exact FullyQualifiedName equality filter.
        let identity = synthetic_method_identity(
            project,
            framework_filter.as_deref().unwrap_or(""),
            class,
            method,
        );
        let label = match request.kind {
            TestRunGroupKind::ClassGroup => format!("Class {class}"),
            _ => format!("Method {method}"),
        };
        return start_run_internal(
            tools,
            request.kind,
            label,
            vec![identity],
            request.configuration,
        );
    }
    if selected.is_empty() {
        return rejected_run(
            "No discovered tests matched the selected test group.".to_string(),
        );
    }
    let label = match request.kind {
        TestRunGroupKind::ClassGroup => format!(
            "Class {}",
            request.class_name.as_deref().unwrap_or_default().trim()
        ),
        TestRunGroupKind::ProjectGroup => format!(
            "Project {}",
            request
                .project_path
                .as_deref()
                .and_then(|path| Path::new(path).file_stem())
                .map(|stem| stem.to_string_lossy().into_owned())
                .unwrap_or_default()
        ),
        TestRunGroupKind::AllTargets => "All test targets".to_string(),
        TestRunGroupKind::ExplicitList => format!("{} selected tests", selected.len()),
        TestRunGroupKind::MethodGroup => format!(
            "Method {}",
            request.method_name.as_deref().unwrap_or_default().trim()
        ),
    };
    start_run_internal(tools, request.kind, label, selected, request.configuration)
}

pub(crate) fn rerun_failed(
    tools: &WorkspaceTools,
    request: TestRerunFailedRequest,
) -> TestRunStartResult {
    let (runnable, unavailable_test_ids, unavailable_display_names) = {
        let inner = lock(tools.inner_arc());
        if let Some(rejection) = run_rejection(tools, &inner) {
            return rejected_run(rejection);
        }
        let project_filter = request
            .project_path
            .as_deref()
            .map(str::trim)
            .filter(|value| !value.is_empty())
            .map(|value| {
                crate::nuget::path_to_string(&crate::nuget::canonicalize_best(
                    Path::new(value),
                ))
            });
        let framework_filter = request
            .framework
            .as_deref()
            .map(str::trim)
            .filter(|value| !value.is_empty());
        let class_filter = request
            .class_name
            .as_deref()
            .map(str::trim)
            .filter(|value| !value.is_empty());
        let visible: HashSet<&str> =
            request.visible_test_ids.iter().map(String::as_str).collect();
        let mut failed: Vec<TestCaseResult> = inner
            .testing
            .latest_results
            .values()
            .filter(|result| result.outcome == TestOutcomeKind::Failed)
            .filter(|result| {
                (visible.is_empty() || visible.contains(result.test_id.as_str()))
                    && project_filter
                        .as_deref()
                        .is_none_or(|project| result.project_path == project)
                    && framework_filter.is_none_or(|framework| result.framework == framework)
                    && class_filter
                        .is_none_or(|class| class_matches(&result.class_name, class))
            })
            .cloned()
            .collect();
        failed.sort_by(|a, b| a.test_id.cmp(&b.test_id));
        let tests_by_id: HashMap<&str, &TestCaseIdentity> = inner
            .testing
            .snapshot
            .tests
            .iter()
            .map(|test| (test.id.as_str(), test))
            .collect();
        let mut runnable = Vec::new();
        let mut runnable_ids = HashSet::new();
        let mut unavailable_test_ids = Vec::new();
        let mut unavailable_display_names = Vec::new();
        for result in failed {
            match tests_by_id.get(result.test_id.as_str()) {
                Some(identity) if runnable_ids.insert(identity.id.clone()) => {
                    runnable.push((*identity).clone());
                }
                Some(_) => {}
                None => {
                    unavailable_test_ids.push(result.test_id.clone());
                    unavailable_display_names.push(result.display_name.clone());
                }
            }
        }
        (runnable, unavailable_test_ids, unavailable_display_names)
    };
    if runnable.is_empty() {
        let reason = if unavailable_test_ids.is_empty() {
            "No failed tests are available to rerun.".to_string()
        } else {
            format!(
                "None of the {} previously failed tests are present in the latest discovered test list.",
                unavailable_test_ids.len()
            )
        };
        return TestRunStartResult {
            started: false,
            run_id: 0,
            snapshot: None,
            rejection_reason: Some(reason),
            ambiguity: None,
            unavailable_test_ids,
            unavailable_display_names,
        };
    }
    let count = runnable.len();
    let mut result = start_run_internal(
        tools,
        TestRunGroupKind::ExplicitList,
        format!("Rerun Failed ({count} tests)"),
        runnable,
        request.configuration,
    );
    if result.started {
        result.unavailable_test_ids = unavailable_test_ids;
        result.unavailable_display_names = unavailable_display_names;
    }
    result
}

fn run_rejection(tools: &WorkspaceTools, inner: &Inner) -> Option<String> {
    if inner.closed {
        Some(tools.closed_message(Some("test execution")))
    } else if !inner.trusted || !tools.valid_workspace() {
        Some(tools.restricted_message(Some("test execution")))
    } else {
        None
    }
}

fn rejected_run(reason: String) -> TestRunStartResult {
    TestRunStartResult {
        started: false,
        run_id: 0,
        snapshot: None,
        rejection_reason: Some(reason),
        ambiguity: None,
        unavailable_test_ids: Vec::new(),
        unavailable_display_names: Vec::new(),
    }
}

fn class_matches(identity_class: &str, requested: &str) -> bool {
    if identity_class == requested {
        return true;
    }
    if !requested.contains('.') {
        if let Some((_, simple)) = identity_class.rsplit_once('.') {
            return simple == requested;
        }
        return identity_class == requested;
    }
    false
}

fn synthetic_method_identity(
    project_path: &str,
    framework: &str,
    class_name: &str,
    method_name: &str,
) -> TestCaseIdentity {
    let fully_qualified_name = format!("{class_name}.{method_name}");
    let project_name = Path::new(project_path)
        .file_stem()
        .map(|stem| stem.to_string_lossy().into_owned())
        .unwrap_or_default();
    let runner = TestRunnerKind::Unknown;
    let id = TestCaseIdentity::canonical_id(
        project_path,
        framework,
        runner,
        &fully_qualified_name,
        &fully_qualified_name,
    );
    TestCaseIdentity {
        id,
        project_path: project_path.to_string(),
        project_name,
        framework: framework.to_string(),
        runner,
        fully_qualified_name: fully_qualified_name.clone(),
        display_name: fully_qualified_name,
        is_parameterized: false,
        method_name: method_name.to_string(),
        class_name: class_name.to_string(),
        parameter_group_key: TestCaseIdentity::canonical_parameter_group(
            project_path,
            framework,
            class_name,
            method_name,
        ),
        source_file: None,
        source_line: None,
    }
}

fn start_run_internal(
    tools: &WorkspaceTools,
    group_kind: TestRunGroupKind,
    scope_label: String,
    identities: Vec<TestCaseIdentity>,
    configuration: DotnetConfiguration,
) -> TestRunStartResult {
    let mut deduped = Vec::new();
    let mut seen = HashSet::new();
    for identity in identities {
        if seen.insert(identity.id.clone()) {
            deduped.push(identity);
        }
    }
    if deduped.is_empty() {
        return rejected_run("No tests were selected to run.".to_string());
    }

    let mut inner = lock(tools.inner_arc());
    if let Some(rejection) = run_rejection(tools, &inner) {
        return rejected_run(rejection);
    }
    let run_id = inner.allocate_id();
    let started_at = now_ms();
    let workspace_path = inner.testing.workspace_path.clone();
    let mut order = Vec::with_capacity(deduped.len());
    let mut results = HashMap::with_capacity(deduped.len());
    let mut identity_map = HashMap::with_capacity(deduped.len());
    let mut ordered_results = Vec::with_capacity(deduped.len());
    for identity in deduped {
        order.push(identity.id.clone());
        let result = new_result(&workspace_path, run_id, &identity, started_at);
        results.insert(identity.id.clone(), result.clone());
        ordered_results.push(result);
        identity_map.insert(identity.id.clone(), identity);
    }
    let queued_count = ordered_results.len() as u32;
    let initial_snapshot = TestRunSnapshot {
        workspace_path: workspace_path.clone(),
        run_id,
        state: TestRunState::Running,
        group_kind: group_kind.clone(),
        scope_label: scope_label.clone(),
        results: ordered_results.clone(),
        passed_count: 0,
        failed_count: 0,
        skipped_count: 0,
        running_count: 0,
        queued_count,
        not_run_count: 0,
        started_at_ms: started_at,
        finished_at_ms: None,
        duration_ms: 0,
        message: None,
    };
    let _ = (&group_kind, &scope_label, &workspace_path);
    let run = Arc::new(TestingRun {
        id: run_id,
        identities: identity_map,
        order,
        data: Mutex::new(RunData {
            terminal: false,
            snapshot: initial_snapshot.clone(),
            results,
        }),
        cancelled: AtomicBool::new(false),
        pgid: Mutex::new(None),
    });
    inner.testing.run_snapshots.insert(run_id, initial_snapshot.clone());
    for result in &ordered_results {
        record_latest_result(&mut inner.testing, result.clone());
    }
    inner.testing.active_runs.insert(run_id, Arc::clone(&run));

    let worker_inner = Arc::clone(tools.inner_arc());
    let worker_run = Arc::clone(&run);
    let workspace = tools.workspace_dir().to_path_buf();
    let worker_configuration = configuration;
    let spawned = thread::Builder::new()
        .name(format!("mink-test-run-{run_id}"))
        .spawn(move || {
            run_test_worker(
                worker_inner,
                workspace,
                worker_run,
                worker_configuration,
            );
        });
    if let Err(error) = spawned {
        inner.testing.active_runs.remove(&run_id);
        let mut data = lock(&run.data);
        data.terminal = true;
        data.snapshot.state = TestRunState::Failed;
        data.snapshot.message =
            Some(format!("Test run could not be started ({error})."));
        data.snapshot.finished_at_ms = Some(now_ms());
        refresh_snapshot(&run, &mut data);
        let snapshot = data.snapshot.clone();
        inner.testing.run_snapshots.insert(run_id, snapshot.clone());
        drop(data);
        drop(inner);
        events::dispatch(Event::TestRunUpdated(snapshot));
        return rejected_run("Test run could not be started.".to_string());
    }
    drop(inner);
    events::dispatch(Event::TestRunUpdated(initial_snapshot.clone()));
    TestRunStartResult {
        started: true,
        run_id,
        snapshot: Some(initial_snapshot),
        rejection_reason: None,
        ambiguity: None,
        unavailable_test_ids: Vec::new(),
        unavailable_display_names: Vec::new(),
    }
}

fn new_result(
    workspace_path: &str,
    run_id: u64,
    identity: &TestCaseIdentity,
    timestamp_ms: u64,
) -> TestCaseResult {
    TestCaseResult {
        workspace_path: workspace_path.to_string(),
        run_id,
        test_id: identity.id.clone(),
        project_path: identity.project_path.clone(),
        project_name: identity.project_name.clone(),
        framework: identity.framework.clone(),
        runner: identity.runner,
        fully_qualified_name: identity.fully_qualified_name.clone(),
        display_name: identity.display_name.clone(),
        class_name: identity.class_name.clone(),
        method_name: identity.method_name.clone(),
        outcome: TestOutcomeKind::Queued,
        duration_ms: None,
        error_message: None,
        expected: None,
        actual: None,
        stdout: None,
        stderr: None,
        skip_reason: None,
        stack_frames: Vec::new(),
        timestamp_ms,
    }
}

fn refresh_snapshot(run: &TestingRun, data: &mut RunData) {
    let mut ordered = Vec::with_capacity(run.order.len());
    let mut passed = 0;
    let mut failed = 0;
    let mut skipped = 0;
    let mut running = 0;
    let mut queued = 0;
    let mut not_run = 0;
    for id in &run.order {
        let Some(result) = data.results.get(id) else {
            continue;
        };
        match result.outcome {
            TestOutcomeKind::Passed => passed += 1,
            TestOutcomeKind::Failed => failed += 1,
            TestOutcomeKind::Skipped => skipped += 1,
            TestOutcomeKind::Running => running += 1,
            TestOutcomeKind::Queued => queued += 1,
            TestOutcomeKind::NotRun => not_run += 1,
        }
        ordered.push(result.clone());
    }
    data.snapshot.results = ordered;
    data.snapshot.passed_count = passed;
    data.snapshot.failed_count = failed;
    data.snapshot.skipped_count = skipped;
    data.snapshot.running_count = running;
    data.snapshot.queued_count = queued;
    data.snapshot.not_run_count = not_run;
    let end = data
        .snapshot
        .finished_at_ms
        .unwrap_or_else(now_ms);
    data.snapshot.duration_ms = end.saturating_sub(data.snapshot.started_at_ms);
}

fn partition_targets(run: &TestingRun) -> Vec<TargetGroup> {
    let mut groups: Vec<TargetGroup> = Vec::new();
    for id in &run.order {
        let Some(identity) = run.identities.get(id) else {
            continue;
        };
        if let Some(group) = groups.iter_mut().find(|group| {
            group.project_path == identity.project_path
                && group.framework == identity.framework
        }) {
            group.test_ids.push(id.clone());
        } else {
            groups.push(TargetGroup {
                project_path: identity.project_path.clone(),
                framework: identity.framework.clone(),
                test_ids: vec![id.clone()],
            });
        }
    }
    groups
}

fn escape_filter_value(value: &str) -> String {
    let mut escaped = String::with_capacity(value.len());
    for ch in value.chars() {
        if matches!(ch, '&' | '|' | '!' | '(' | ')' | '~' | '=' | '\\') {
            escaped.push('\\');
        }
        escaped.push(ch);
    }
    escaped
}

fn build_filter(run: &TestingRun, test_ids: &[String]) -> String {
    let mut seen = HashSet::new();
    let mut clauses = Vec::new();
    for id in test_ids {
        let Some(identity) = run.identities.get(id) else {
            continue;
        };
        if !seen.insert(identity.fully_qualified_name.clone()) {
            continue;
        }
        clauses.push(format!(
            "FullyQualifiedName={}",
            escape_filter_value(&identity.fully_qualified_name)
        ));
    }
    clauses.join("|")
}

fn is_run_terminal(inner: &Arc<Mutex<Inner>>, run: &Arc<TestingRun>) -> bool {
    let guard = lock(inner);
    let active = guard
        .testing
        .active_runs
        .get(&run.id)
        .is_some_and(|current| Arc::ptr_eq(current, run));
    if !active {
        return true;
    }
    lock(&run.data).terminal || run.cancelled.load(Ordering::SeqCst)
}

fn run_test_worker(
    inner: Arc<Mutex<Inner>>,
    workspace: PathBuf,
    run: Arc<TestingRun>,
    configuration: DotnetConfiguration,
) {
    let run_dir = std::env::temp_dir().join(format!(
        "mink-test-run-{}-{}",
        std::process::id(),
        run.id
    ));
    let _ = fs::remove_dir_all(&run_dir);
    if let Err(error) = fs::create_dir_all(&run_dir) {
        let events = finalize_run(
            &inner,
            &run,
            TestRunState::Failed,
            Some(format!("Could not create test results directory ({error}).")),
        );
        dispatch_all(events);
        return;
    }
    let groups = partition_targets(&run);
    let mut failure_message: Option<String> = None;
    let mut consumed_trx = HashSet::new();

    for (index, group) in groups.iter().enumerate() {
        if is_run_terminal(&inner, &run) {
            let _ = fs::remove_dir_all(&run_dir);
            return;
        }
        let events = mark_group_running(&inner, &run, &group.test_ids);
        dispatch_all(events);
        if is_run_terminal(&inner, &run) {
            let _ = fs::remove_dir_all(&run_dir);
            return;
        }

        let filter = build_filter(&run, &group.test_ids);
        let trx_name = format!("results-{index}.trx");
        let mut command = crate::capability::dotnet(&workspace);
        command
            .arg("test")
            .arg(&group.project_path)
            .arg("--configuration")
            .arg(configuration.as_str());
        if !group.framework.is_empty() {
            command.arg("--framework").arg(&group.framework);
        }
        command
            .arg("--filter")
            .arg(&filter)
            .arg("--results-directory")
            .arg(&run_dir)
            .arg("--logger")
            .arg(format!("trx;LogFileName={trx_name}"))
            .stdout(Stdio::piped())
            .stderr(Stdio::piped());
        let mut child = match spawn_group(&mut command) {
            Ok(child) => child,
            Err(error) => {
                failure_message = Some(format!(
                    "dotnet test could not be started for {} ({error}). {}",
                    group.project_path,
                    crate::capability::INSTALL
                ));
                break;
            }
        };
        let pgid = child.id() as i32;
        *lock(&run.pgid) = Some(pgid);
        if is_run_terminal(&inner, &run) {
            crate::tools::notify_process_group(pgid, crate::tools::SIGKILL);
            let _ = child.wait();
            clear_run_pgid(&run, pgid);
            let _ = fs::remove_dir_all(&run_dir);
            return;
        }
        let index = Arc::new(NameIndex::new(&run, &group.test_ids));
        let stdout_pipe = child.stdout.take();
        let stderr_pipe = child.stderr.take();
        let stdout_handle = stdout_pipe.map(|pipe| {
            spawn_console_reader(
                pipe,
                Arc::clone(&inner),
                Arc::clone(&run),
                Arc::clone(&index),
            )
        });
        let stderr_handle = stderr_pipe.map(|pipe| spawn_stderr_reader(pipe));
        let status = child.wait();
        crate::tools::notify_process_group(pgid, crate::tools::SIGKILL);
        if let Some(handle) = stdout_handle {
            let _ = handle.join();
        }
        let stderr = stderr_handle
            .and_then(|handle| handle.join().ok())
            .unwrap_or_default();
        clear_run_pgid(&run, pgid);
        if is_run_terminal(&inner, &run) {
            let _ = fs::remove_dir_all(&run_dir);
            return;
        }

        let expected_trx = run_dir.join(&trx_name);
        let trx_path = if expected_trx.is_file() {
            consumed_trx.insert(trx_name.clone());
            Some(expected_trx)
        } else {
            find_unconsumed_trx(&run_dir, &mut consumed_trx)
        };
        if let Some(trx_path) = trx_path
            && let Ok(records) = parse_trx_file(&trx_path)
        {
            let mutations =
                match_trx_records(&run, &index, records, &group.test_ids);
            let events = apply_mutations(&inner, &run, mutations);
            dispatch_all(events);
        }
        if is_run_terminal(&inner, &run) {
            let _ = fs::remove_dir_all(&run_dir);
            return;
        }

        let events = mark_group_not_run(&inner, &run, &group.test_ids);
        dispatch_all(events);

        if status.as_ref().is_err() || !status.as_ref().is_ok_and(|s| s.success()) {
            let completed = group_completed_count(&inner, &run, &group.test_ids);
            if completed == 0 {
                let detail = first_meaningful_line(&stderr)
                    .unwrap_or_else(|| describe_status(Some(&status)));
                failure_message = Some(format!(
                    "dotnet test failed for {}: {detail}",
                    group.project_path
                ));
            }
        }
    }

    let any_completed = {
        let data = lock(&run.data);
        run.order.iter().any(|id| {
            data.results.get(id).is_some_and(|result| {
                matches!(
                    result.outcome,
                    TestOutcomeKind::Passed
                        | TestOutcomeKind::Failed
                        | TestOutcomeKind::Skipped
                )
            })
        })
    };
    let final_state = if any_completed || failure_message.is_none() {
        TestRunState::Completed
    } else {
        TestRunState::Failed
    };
    let _ = fs::remove_dir_all(&run_dir);
    let events = finalize_run(&inner, &run, final_state, failure_message);
    dispatch_all(events);
}

fn group_completed_count(
    inner: &Arc<Mutex<Inner>>,
    run: &Arc<TestingRun>,
    test_ids: &[String],
) -> usize {
    let guard = lock(inner);
    if !guard
        .testing
        .active_runs
        .get(&run.id)
        .is_some_and(|current| Arc::ptr_eq(current, run))
    {
        return 0;
    }
    let data = lock(&run.data);
    test_ids
        .iter()
        .filter(|id| {
            data.results.get(*id).is_some_and(|result| {
                matches!(
                    result.outcome,
                    TestOutcomeKind::Passed
                        | TestOutcomeKind::Failed
                        | TestOutcomeKind::Skipped
                )
            })
        })
        .count()
}

fn clear_run_pgid(run: &TestingRun, pgid: i32) {
    let mut slot = lock(&run.pgid);
    if *slot == Some(pgid) {
        *slot = None;
    }
}

fn find_unconsumed_trx(
    run_dir: &Path,
    consumed: &mut HashSet<String>,
) -> Option<PathBuf> {
    let entries = fs::read_dir(run_dir).ok()?;
    for entry in entries.flatten() {
        let path = entry.path();
        if path.extension().and_then(|ext| ext.to_str()) != Some("trx") {
            continue;
        }
        let name = path.file_name()?.to_string_lossy().into_owned();
        if consumed.insert(name) {
            return Some(path);
        }
    }
    None
}

fn spawn_console_reader(
    pipe: impl Read + Send + 'static,
    inner: Arc<Mutex<Inner>>,
    run: Arc<TestingRun>,
    index: Arc<NameIndex>,
) -> thread::JoinHandle<()> {
    thread::spawn(move || {
        let mut reader = BufReader::new(pipe);
        let mut buffer = Vec::new();
        loop {
            buffer.clear();
            match reader
                .by_ref()
                .take(MAX_CONSOLE_LINE_BYTES as u64)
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
                    if let Some(update) = parse_console_line(&text) {
                        let events =
                            apply_console_update(&inner, &run, &index, update);
                        dispatch_all(events);
                    }
                }
            }
        }
    })
}

fn spawn_stderr_reader(pipe: impl Read + Send + 'static) -> thread::JoinHandle<String> {
    thread::spawn(move || {
        let mut reader = BufReader::new(pipe);
        let mut output = String::new();
        let mut buffer = Vec::new();
        loop {
            buffer.clear();
            match reader
                .by_ref()
                .take(MAX_CONSOLE_LINE_BYTES as u64)
                .read_until(b'\n', &mut buffer)
            {
                Ok(0) | Err(_) => break,
                Ok(_) => {
                    let text = String::from_utf8_lossy(&buffer);
                    if output.len() + text.len() > MAX_STDERR_BYTES {
                        continue;
                    }
                    output.push_str(&text);
                }
            }
        }
        output
    })
}

fn parse_console_line(line: &str) -> Option<ConsoleUpdate> {
    let mut trimmed = line.trim();
    if trimmed.is_empty() {
        return None;
    }
    if trimmed.starts_with('[')
        && let Some(end) = trimmed.find(']')
    {
        let after = trimmed[end + 1..].trim_start();
        if ["Passed ", "Failed ", "Skipped ", "Running ", "Started "]
            .iter()
            .any(|prefix| after.starts_with(prefix))
        {
            trimmed = after;
        }
    }
    let (outcome, rest) = if let Some(rest) = trimmed.strip_prefix("Passed ") {
        (TestOutcomeKind::Passed, rest)
    } else if let Some(rest) = trimmed.strip_prefix("Failed ") {
        (TestOutcomeKind::Failed, rest)
    } else if let Some(rest) = trimmed.strip_prefix("Skipped ") {
        (TestOutcomeKind::Skipped, rest)
    } else if let Some(rest) = trimmed.strip_prefix("Running ") {
        (TestOutcomeKind::Running, rest)
    } else if let Some(rest) = trimmed.strip_prefix("Started ") {
        (TestOutcomeKind::Running, rest)
    } else {
        return None;
    };
    let rest = rest.trim_start();
    let (name, duration_ms) = split_trailing_duration(rest);
    if name.is_empty() {
        return None;
    }
    Some(ConsoleUpdate {
        name,
        outcome,
        duration_ms,
    })
}

fn split_trailing_duration(rest: &str) -> (String, Option<u64>) {
    if rest.ends_with(']')
        && let Some(open) = rest.rfind('[')
    {
        let inside = &rest[open + 1..rest.len() - 1];
        if inside.contains("ms") || inside.contains(" s") || inside.ends_with('s') {
            let name = rest[..open].trim_end();
            if !name.is_empty() {
                return (name.to_string(), parse_duration_text(inside));
            }
        }
    }
    (rest.trim().to_string(), None)
}

fn parse_duration_text(text: &str) -> Option<u64> {
    let cleaned = text.trim().trim_start_matches('<').trim();
    let mut parts = cleaned.split_whitespace();
    let number = parts.next()?.parse::<f64>().ok()?;
    let unit = parts
        .next()
        .unwrap_or("ms")
        .to_ascii_lowercase();
    let multiplier = if unit.starts_with("ms") {
        1.0
    } else if unit.starts_with('s') {
        1000.0
    } else if unit.starts_with('m') {
        60_000.0
    } else {
        1.0
    };
    Some((number * multiplier).round() as u64)
}

fn apply_console_update(
    inner: &Arc<Mutex<Inner>>,
    run: &Arc<TestingRun>,
    index: &NameIndex,
    update: ConsoleUpdate,
) -> Vec<Event> {
    let Some(test_id) = index.match_name(&update.name) else {
        return Vec::new();
    };
    let mut inner_guard = lock(inner);
    let Some(current) = inner_guard.testing.active_runs.get(&run.id) else {
        return Vec::new();
    };
    if !Arc::ptr_eq(current, run) {
        return Vec::new();
    }
    let mut data = lock(&run.data);
    if data.terminal {
        return Vec::new();
    }
    let Some(result) = data.results.get_mut(&test_id) else {
        return Vec::new();
    };
    match update.outcome {
        TestOutcomeKind::Running => {
            if matches!(
                result.outcome,
                TestOutcomeKind::Queued | TestOutcomeKind::Running | TestOutcomeKind::NotRun
            ) {
                result.outcome = TestOutcomeKind::Running;
                result.timestamp_ms = now_ms();
            } else {
                return Vec::new();
            }
        }
        outcome => {
            result.outcome = outcome;
            if update.duration_ms.is_some() {
                result.duration_ms = update.duration_ms;
            }
            result.timestamp_ms = now_ms();
        }
    }
    let result_clone = result.clone();
    refresh_snapshot(run, &mut data);
    let snapshot = data.snapshot.clone();
    inner_guard
        .testing
        .run_snapshots
        .insert(run.id, snapshot.clone());
    let accepted = record_latest_result(&mut inner_guard.testing, result_clone.clone());
    drop(data);
    drop(inner_guard);
    let mut events = Vec::new();
    if accepted {
        events.push(Event::TestCaseUpdated(result_clone));
    }
    events.push(Event::TestRunUpdated(snapshot));
    events
}

fn mark_group_running(
    inner: &Arc<Mutex<Inner>>,
    run: &Arc<TestingRun>,
    test_ids: &[String],
) -> Vec<Event> {
    let mut inner_guard = lock(inner);
    if !inner_guard
        .testing
        .active_runs
        .get(&run.id)
        .is_some_and(|current| Arc::ptr_eq(current, run))
    {
        return Vec::new();
    }
    let mut data = lock(&run.data);
    if data.terminal {
        return Vec::new();
    }
    let mut changed = Vec::new();
    for id in test_ids {
        if let Some(result) = data.results.get_mut(id)
            && result.outcome == TestOutcomeKind::Queued
        {
            result.outcome = TestOutcomeKind::Running;
            result.timestamp_ms = now_ms();
            changed.push(result.clone());
        }
    }
    if changed.is_empty() {
        return Vec::new();
    }
    refresh_snapshot(run, &mut data);
    let snapshot = data.snapshot.clone();
    inner_guard
        .testing
        .run_snapshots
        .insert(run.id, snapshot.clone());
    let mut accepted = Vec::new();
    for case in changed {
        if record_latest_result(&mut inner_guard.testing, case.clone()) {
            accepted.push(case);
        }
    }
    drop(data);
    drop(inner_guard);
    let mut events: Vec<Event> = accepted
        .into_iter()
        .map(Event::TestCaseUpdated)
        .collect();
    events.push(Event::TestRunUpdated(snapshot));
    events
}

fn mark_group_not_run(
    inner: &Arc<Mutex<Inner>>,
    run: &Arc<TestingRun>,
    test_ids: &[String],
) -> Vec<Event> {
    let mut inner_guard = lock(inner);
    if !inner_guard
        .testing
        .active_runs
        .get(&run.id)
        .is_some_and(|current| Arc::ptr_eq(current, run))
    {
        return Vec::new();
    }
    let mut data = lock(&run.data);
    if data.terminal {
        return Vec::new();
    }
    let mut changed = Vec::new();
    for id in test_ids {
        if let Some(result) = data.results.get_mut(id)
            && matches!(
                result.outcome,
                TestOutcomeKind::Queued | TestOutcomeKind::Running
            )
        {
            clear_to_not_run(result);
            changed.push(result.clone());
        }
    }
    if changed.is_empty() {
        return Vec::new();
    }
    refresh_snapshot(run, &mut data);
    let snapshot = data.snapshot.clone();
    inner_guard
        .testing
        .run_snapshots
        .insert(run.id, snapshot.clone());
    let mut accepted = Vec::new();
    for case in changed {
        if record_latest_result(&mut inner_guard.testing, case.clone()) {
            accepted.push(case);
        }
    }
    drop(data);
    drop(inner_guard);
    let mut events: Vec<Event> = accepted
        .into_iter()
        .map(Event::TestCaseUpdated)
        .collect();
    events.push(Event::TestRunUpdated(snapshot));
    events
}

fn apply_mutations(
    inner: &Arc<Mutex<Inner>>,
    run: &Arc<TestingRun>,
    mutations: Vec<ResultMutation>,
) -> Vec<Event> {
    if mutations.is_empty() {
        return Vec::new();
    }
    let mut inner_guard = lock(inner);
    if !inner_guard
        .testing
        .active_runs
        .get(&run.id)
        .is_some_and(|current| Arc::ptr_eq(current, run))
    {
        return Vec::new();
    }
    let mut data = lock(&run.data);
    if data.terminal {
        return Vec::new();
    }
    let mut changed = Vec::new();
    for mutation in mutations {
        let Some(result) = data.results.get_mut(&mutation.test_id) else {
            continue;
        };
        result.outcome = mutation.outcome;
        result.duration_ms = mutation.duration_ms;
        result.error_message = mutation.error_message;
        result.expected = mutation.expected;
        result.actual = mutation.actual;
        result.stdout = mutation.stdout;
        result.stderr = mutation.stderr;
        result.skip_reason = mutation.skip_reason;
        result.stack_frames = mutation.stack_frames;
        result.timestamp_ms = now_ms();
        changed.push(result.clone());
    }
    if changed.is_empty() {
        return Vec::new();
    }
    refresh_snapshot(run, &mut data);
    let snapshot = data.snapshot.clone();
    inner_guard
        .testing
        .run_snapshots
        .insert(run.id, snapshot.clone());
    let mut accepted = Vec::new();
    for case in changed {
        if record_latest_result(&mut inner_guard.testing, case.clone()) {
            accepted.push(case);
        }
    }
    write_cache(&inner_guard.testing);
    drop(data);
    drop(inner_guard);
    let mut events: Vec<Event> = accepted
        .into_iter()
        .map(Event::TestCaseUpdated)
        .collect();
    events.push(Event::TestRunUpdated(snapshot));
    events
}

fn clear_to_not_run(result: &mut TestCaseResult) {
    result.outcome = TestOutcomeKind::NotRun;
    result.duration_ms = None;
    result.error_message = None;
    result.expected = None;
    result.actual = None;
    result.stdout = None;
    result.stderr = None;
    result.skip_reason = None;
    result.stack_frames.clear();
    result.timestamp_ms = now_ms();
}

fn finalize_run(
    inner: &Arc<Mutex<Inner>>,
    run: &Arc<TestingRun>,
    final_state: TestRunState,
    message: Option<String>,
) -> Vec<Event> {
    let mut inner_guard = lock(inner);
    let Some(current) = inner_guard.testing.active_runs.get(&run.id) else {
        return Vec::new();
    };
    if !Arc::ptr_eq(current, run) {
        return Vec::new();
    }
    inner_guard.testing.active_runs.remove(&run.id);
    let mut data = lock(&run.data);
    if data.terminal {
        return Vec::new();
    }
    data.terminal = true;
    run.cancelled.store(true, Ordering::SeqCst);
    let mut changed = Vec::new();
    for id in &run.order {
        if let Some(result) = data.results.get_mut(id)
            && matches!(
                result.outcome,
                TestOutcomeKind::Queued | TestOutcomeKind::Running
            )
        {
            clear_to_not_run(result);
            changed.push(result.clone());
        }
    }
    let finished = now_ms();
    data.snapshot.state = final_state;
    data.snapshot.finished_at_ms = Some(finished);
    data.snapshot.message = message;
    refresh_snapshot(run, &mut data);
    let snapshot = data.snapshot.clone();
    inner_guard
        .testing
        .run_snapshots
        .insert(run.id, snapshot.clone());
    let mut accepted = Vec::new();
    for case in changed {
        if record_latest_result(&mut inner_guard.testing, case.clone()) {
            accepted.push(case);
        }
    }
    write_cache(&inner_guard.testing);
    drop(data);
    drop(inner_guard);
    let mut events: Vec<Event> = accepted
        .into_iter()
        .map(Event::TestCaseUpdated)
        .collect();
    events.push(Event::TestRunUpdated(snapshot));
    events
}

fn describe_status(status: Option<&std::io::Result<std::process::ExitStatus>>) -> String {
    match status {
        Some(Ok(status)) => format!("exit status {status}"),
        Some(Err(error)) => format!("wait error {error}"),
        None => "process did not exit".to_string(),
    }
}

fn first_meaningful_line(text: &str) -> Option<String> {
    let line = text
        .lines()
        .map(str::trim)
        .filter(|line| !line.is_empty())
        .find(|line| {
            let lower = line.to_ascii_lowercase();
            lower.contains("error") || lower.contains("failed") || lower.contains("no test")
        })
        .or_else(|| text.lines().map(str::trim).find(|line| !line.is_empty()))?;
    Some(line.chars().take(400).collect())
}

fn dispatch_all(events: Vec<Event>) {
    for event in events {
        events::dispatch(event);
    }
}

// ---------------------------------------------------------------------------
// TRX parsing
// ---------------------------------------------------------------------------

fn parse_trx_file(path: &Path) -> Result<Vec<TrxRecord>, ()> {
    let bytes = crate::nuget::read_bounded(path, MAX_TRX_BYTES)?;
    let text = crate::nuget::decode_xml_text(&bytes)?;
    if crate::nuget::contains_forbidden_xml_decl(&text) {
        return Err(());
    }
    let document = Document::parse(&text).map_err(|_| ())?;
    let mut definitions: HashMap<String, (Option<String>, Option<String>)> = HashMap::new();
    for node in document
        .descendants()
        .filter(|node| node.is_element() && node.tag_name().name() == "UnitTest")
    {
        let Some(id) = node.attribute("id") else {
            continue;
        };
        let method = node
            .children()
            .find(|child| child.is_element() && child.tag_name().name() == "TestMethod");
        let class_name = method
            .and_then(|method| method.attribute("className"))
            .map(str::trim)
            .filter(|value| !value.is_empty())
            .map(str::to_string);
        let method_name = method
            .and_then(|method| method.attribute("name"))
            .map(str::trim)
            .filter(|value| !value.is_empty())
            .map(str::to_string);
        definitions.insert(id.to_string(), (class_name, method_name));
    }

    let mut records = Vec::new();
    for node in document
        .descendants()
        .filter(|node| node.is_element() && node.tag_name().name() == "UnitTestResult")
    {
        let Some(test_name) = node.attribute("testName").map(str::trim) else {
            continue;
        };
        if test_name.is_empty() {
            continue;
        }
        let raw_outcome = node.attribute("outcome").unwrap_or("");
        let outcome = map_trx_outcome(raw_outcome);
        let duration_ms = node
            .attribute("duration")
            .and_then(parse_trx_duration);
        let test_id_attr = node.attribute("testId");
        let (class_name, method_name) = test_id_attr
            .and_then(|id| definitions.get(id))
            .cloned()
            .unwrap_or((None, None));

        let output = node
            .children()
            .find(|child| child.is_element() && child.tag_name().name() == "Output");
        let stdout = output
            .and_then(|output| descendant_text(output, "StdOut"))
            .filter(|value| !value.is_empty());
        let stderr = output
            .and_then(|output| descendant_text(output, "StdErr"))
            .filter(|value| !value.is_empty());
        let error_info = output.and_then(|output| {
            output
                .children()
                .find(|child| child.is_element() && child.tag_name().name() == "ErrorInfo")
                .or_else(|| {
                    output.descendants().find(|child| {
                        child.is_element() && child.tag_name().name() == "ErrorInfo"
                    })
                })
        });
        let raw_message = error_info
            .and_then(|info| descendant_text(info, "Message"))
            .filter(|value| !value.is_empty());
        let raw_stack = error_info
            .and_then(|info| descendant_text(info, "StackTrace"))
            .filter(|value| !value.is_empty());

        let (error_message, expected, actual, stack_frames, skip_reason) = match outcome {
            TestOutcomeKind::Failed => {
                let message = raw_message.clone();
                let (expected, actual) = extract_expected_actual(message.as_deref());
                let frames = raw_stack
                    .as_deref()
                    .map(parse_stack_trace)
                    .unwrap_or_default();
                (message, expected, actual, frames, None)
            }
            TestOutcomeKind::Skipped => {
                let reason = raw_message
                    .clone()
                    .or_else(|| stdout.clone())
                    .or_else(|| stderr.clone());
                (None, None, None, Vec::new(), reason)
            }
            _ => (None, None, None, Vec::new(), None),
        };
        records.push(TrxRecord {
            test_name: test_name.to_string(),
            class_name,
            method_name,
            outcome,
            duration_ms,
            error_message,
            expected,
            actual,
            stdout,
            stderr,
            skip_reason,
            stack_frames,
        });
    }
    Ok(records)
}

fn map_trx_outcome(raw: &str) -> TestOutcomeKind {
    match raw.trim().to_ascii_lowercase().as_str() {
        "passed" => TestOutcomeKind::Passed,
        "failed" | "error" | "timeout" | "aborted" => TestOutcomeKind::Failed,
        "notexecuted" | "inconclusive" | "notrunnable" | "pending" | "disconnected" => {
            TestOutcomeKind::Skipped
        }
        "passedbutrunaborted" | "warning" => TestOutcomeKind::Passed,
        _ => TestOutcomeKind::Skipped,
    }
}

fn descendant_text(node: roxmltree::Node<'_, '_>, tag: &str) -> Option<String> {
    let target = node
        .descendants()
        .find(|child| child.is_element() && child.tag_name().name() == tag)?;
    let text: String = target
        .descendants()
        .filter(|child| child.is_text())
        .filter_map(|child| child.text())
        .collect();
    let trimmed = text.trim();
    if trimmed.is_empty() {
        None
    } else {
        Some(trimmed.to_string())
    }
}

fn parse_trx_duration(text: &str) -> Option<u64> {
    let trimmed = text.trim();
    let parts: Vec<&str> = trimmed.split(':').collect();
    let (days, hours, minutes, seconds) = match parts.as_slice() {
        [hours, minutes, seconds] => (
            0.0,
            hours.parse::<f64>().ok()?,
            minutes.parse::<f64>().ok()?,
            seconds.parse::<f64>().ok()?,
        ),
        [days, hours, minutes, seconds] => (
            days.parse::<f64>().ok()?,
            hours.parse::<f64>().ok()?,
            minutes.parse::<f64>().ok()?,
            seconds.parse::<f64>().ok()?,
        ),
        _ => return None,
    };
    let total_seconds = days * 86_400.0 + hours * 3_600.0 + minutes * 60.0 + seconds;
    if total_seconds < 0.0 {
        None
    } else {
        Some((total_seconds * 1000.0).round() as u64)
    }
}

fn extract_expected_actual(message: Option<&str>) -> (Option<String>, Option<String>) {
    let Some(message) = message else {
        return (None, None);
    };
    let mut expected = None;
    let mut actual = None;
    for line in message.lines() {
        let trimmed = line.trim();
        if expected.is_none() {
            if let Some(value) = trimmed.strip_prefix("Expected:") {
                expected = nonempty(value.trim());
                continue;
            }
        }
        if actual.is_none() {
            if let Some(value) = trimmed.strip_prefix("Actual:") {
                actual = nonempty(value.trim());
                continue;
            }
            if let Some((_, value)) = trimmed.split_once("But was:") {
                actual = nonempty(value.trim());
            }
        }
    }
    (expected, actual)
}

fn nonempty(value: &str) -> Option<String> {
    if value.is_empty() {
        None
    } else {
        Some(value.to_string())
    }
}

fn parse_stack_trace(text: &str) -> Vec<TestStackFrame> {
    let mut frames = Vec::new();
    for raw in text.lines() {
        if frames.len() >= MAX_STACK_FRAMES {
            break;
        }
        let trimmed = raw.trim();
        if trimmed.is_empty() {
            continue;
        }
        if trimmed.contains("End of stack trace") {
            continue;
        }
        let body = trimmed.strip_prefix("at ").unwrap_or(trimmed);
        let (symbol, location) = if let Some((symbol, location)) = body.rsplit_once(" in ") {
            let (file_path, line) = if let Some(index) = location.rfind(":line ") {
                let line = location[index + 6..]
                    .trim()
                    .parse::<u32>()
                    .ok();
                (location[..index].trim(), line)
            } else {
                (location.trim(), None)
            };
            (symbol.trim(), Some((file_path.to_string(), line)))
        } else {
            (body.trim(), None)
        };
        if symbol.is_empty() && location.is_none() {
            continue;
        }
        let (file_path, file_name, line) = match location {
            Some((path, line)) if !path.is_empty() => {
                let file_name = path
                    .rsplit(['/', '\\'])
                    .next()
                    .filter(|name| !name.is_empty())
                    .map(str::to_string);
                (Some(path), file_name, line)
            }
            _ => (None, None, None),
        };
        frames.push(TestStackFrame {
            file_path,
            file_name,
            line,
            symbol: symbol.to_string(),
        });
    }
    frames
}

fn match_trx_records(
    run: &TestingRun,
    index: &NameIndex,
    records: Vec<TrxRecord>,
    group_ids: &[String],
) -> Vec<ResultMutation> {
    let mut claimed = HashSet::new();
    let mut mutations = Vec::new();
    for record in records {
        let matched = match_trx_record(run, index, &record, group_ids, &claimed);
        let Some(test_id) = matched else {
            continue;
        };
        claimed.insert(test_id.clone());
        mutations.push(ResultMutation {
            test_id,
            outcome: record.outcome,
            duration_ms: record.duration_ms,
            error_message: record.error_message,
            expected: record.expected,
            actual: record.actual,
            stdout: record.stdout,
            stderr: record.stderr,
            skip_reason: record.skip_reason,
            stack_frames: record.stack_frames,
        });
    }
    mutations
}

fn match_trx_record(
    run: &TestingRun,
    index: &NameIndex,
    record: &TrxRecord,
    group_ids: &[String],
    claimed: &HashSet<String>,
) -> Option<String> {
    if let Some(id) = index.match_name(&record.test_name)
        && !claimed.contains(&id)
    {
        return Some(id);
    }
    if let (Some(class), Some(method)) =
        (record.class_name.as_deref(), record.method_name.as_deref())
    {
        let fq = format!("{class}.{method}");
        if let Some(id) = index.match_name(&fq)
            && !claimed.contains(&id)
        {
            return Some(id);
        }
        let mut candidates: Vec<String> = Vec::new();
        for id in group_ids {
            if claimed.contains(id) {
                continue;
            }
            let Some(identity) = run.identities.get(id) else {
                continue;
            };
            let class_matches = identity.class_name == class
                || identity.class_name.ends_with(&format!(".{class}"))
                || class.ends_with(&format!(".{}", identity.class_name));
            if class_matches && identity.method_name == method {
                candidates.push(id.clone());
            }
        }
        if !candidates.is_empty() {
            return Some(candidates.remove(0));
        }
    }
    let base = record
        .test_name
        .split('(')
        .next()
        .unwrap_or(&record.test_name)
        .trim();
    for id in group_ids {
        if claimed.contains(id) {
            continue;
        }
        if let Some(identity) = run.identities.get(id)
            && identity.fully_qualified_name == base
        {
            return Some(id.clone());
        }
    }
    None
}

// ---------------------------------------------------------------------------
// Cancellation and shutdown
// ---------------------------------------------------------------------------

pub(crate) fn cancel_run(tools: &WorkspaceTools, run_id: u64) {
    let (pgid, events) = {
        let mut inner = lock(tools.inner_arc());
        let Some(run) = inner.testing.active_runs.remove(&run_id) else {
            return;
        };
        let pgid = *lock(&run.pgid);
        let mut data = lock(&run.data);
        if data.terminal {
            return;
        }
        data.terminal = true;
        run.cancelled.store(true, Ordering::SeqCst);
        let mut changed = Vec::new();
        for id in &run.order {
            if let Some(result) = data.results.get_mut(id)
                && matches!(
                    result.outcome,
                    TestOutcomeKind::Queued | TestOutcomeKind::Running
                )
            {
                clear_to_not_run(result);
                changed.push(result.clone());
            }
        }
        data.snapshot.state = TestRunState::Cancelled;
        data.snapshot.message = Some("Test run was cancelled.".to_string());
        data.snapshot.finished_at_ms = Some(now_ms());
        refresh_snapshot(&run, &mut data);
        let snapshot = data.snapshot.clone();
        inner
            .testing
            .run_snapshots
            .insert(run.id, snapshot.clone());
        let mut accepted = Vec::new();
        for case in changed {
            if record_latest_result(&mut inner.testing, case.clone()) {
                accepted.push(case);
            }
        }
        write_cache(&inner.testing);
        drop(data);
        let mut events: Vec<Event> = accepted
            .into_iter()
            .map(Event::TestCaseUpdated)
            .collect();
        events.push(Event::TestRunUpdated(snapshot));
        (pgid, events)
    };
    if let Some(pgid) = pgid {
        crate::tools::notify_process_group(pgid, crate::tools::SIGKILL);
        crate::tools::wait_group_gone(pgid, Duration::from_millis(300));
    }
    let run_dir = std::env::temp_dir().join(format!(
        "mink-test-run-{}-{}",
        std::process::id(),
        run_id
    ));
    let _ = fs::remove_dir_all(&run_dir);
    dispatch_all(events);
}

pub(crate) fn shutdown_locked(
    inner: &mut Inner,
    reason_suffix: &str,
) -> (Vec<i32>, Vec<Event>, Vec<String>) {
    let runs: Vec<Arc<TestingRun>> = inner
        .testing
        .active_runs
        .values()
        .cloned()
        .collect();
    inner.testing.active_runs.clear();
    let mut pgids = Vec::new();
    let mut events = Vec::new();
    let mut interrupted = Vec::new();
    for run in runs {
        if let Some(pgid) = *lock(&run.pgid)
            && pgid > 0
        {
            pgids.push(pgid);
        }
        interrupted.push("test run".to_string());
        let mut data = lock(&run.data);
        if data.terminal {
            continue;
        }
        data.terminal = true;
        run.cancelled.store(true, Ordering::SeqCst);
        let mut changed = Vec::new();
        for id in &run.order {
            if let Some(result) = data.results.get_mut(id)
                && matches!(
                    result.outcome,
                    TestOutcomeKind::Queued | TestOutcomeKind::Running
                )
            {
                clear_to_not_run(result);
                changed.push(result.clone());
            }
        }
        data.snapshot.state = TestRunState::Cancelled;
        data.snapshot.message = Some(format!("Test run was cancelled{reason_suffix}."));
        data.snapshot.finished_at_ms = Some(now_ms());
        refresh_snapshot(&run, &mut data);
        let snapshot = data.snapshot.clone();
        inner
            .testing
            .run_snapshots
            .insert(run.id, snapshot.clone());
        let mut accepted = Vec::new();
        for case in changed {
            if record_latest_result(&mut inner.testing, case.clone()) {
                accepted.push(case);
            }
        }
        drop(data);
        for case in accepted {
            events.push(Event::TestCaseUpdated(case));
        }
        events.push(Event::TestRunUpdated(snapshot));
    }
    if !events.is_empty() {
        write_cache(&inner.testing);
    }
    (pgids, events, interrupted)
}

