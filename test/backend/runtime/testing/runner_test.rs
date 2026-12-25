// Tests for testing::runner (#110 single run, #111 groups/cancel, #112 live
// outcomes/TRX, #113 rerun failed).
use std::env;
use std::ffi::OsString;
use std::fs;
use std::os::unix::fs::PermissionsExt;
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::{Arc, Condvar, Mutex, MutexGuard};
use std::thread;
use std::time::{Duration, Instant};

use mink_runtime::dotnet::targets::DotnetConfiguration;
use mink_runtime::events::{Event, subscribe, unsubscribe};
use mink_runtime::testing::*;
use mink_runtime::tools::WorkspaceTools;

static NEXT_TEMP: AtomicU64 = AtomicU64::new(0);
static PATH_LOCK: Mutex<()> = Mutex::new(());

struct TempRoot {
    path: PathBuf,
}

impl TempRoot {
    fn new(label: &str) -> Self {
        let id = NEXT_TEMP.fetch_add(1, Ordering::Relaxed);
        let path = env::temp_dir().join(format!(
            "mink-test-runner-{label}-{}-{id}",
            std::process::id()
        ));
        let _ = fs::remove_dir_all(&path);
        fs::create_dir_all(&path).expect("create temp root");
        Self {
            path: fs::canonicalize(&path).unwrap_or(path),
        }
    }

    fn path(&self) -> &Path {
        &self.path
    }
}

impl Drop for TempRoot {
    fn drop(&mut self) {
        let _ = fs::remove_dir_all(&self.path);
    }
}

struct PathGuard {
    _guard: MutexGuard<'static, ()>,
    old: Option<OsString>,
}

impl PathGuard {
    fn prepend(dir: &Path) -> Self {
        let guard = PATH_LOCK.lock().unwrap_or_else(|p| p.into_inner());
        let old = env::var_os("PATH");
        let mut value = OsString::from(dir.as_os_str());
        if let Some(old) = &old
            && !old.is_empty()
        {
            value.push(":");
            value.push(old);
        }
        value.push(":/bin:/usr/bin:/usr/sbin:/sbin");
        unsafe { env::set_var("PATH", value) };
        Self { _guard: guard, old }
    }
}

impl Drop for PathGuard {
    fn drop(&mut self) {
        unsafe {
            match &self.old {
                Some(old) => env::set_var("PATH", old),
                None => env::remove_var("PATH"),
            }
        }
    }
}

fn write(path: &Path, contents: &str) {
    if let Some(parent) = path.parent() {
        fs::create_dir_all(parent).expect("create parent");
    }
    fs::write(path, contents).expect("write file");
}

fn canonical_string(path: &Path) -> String {
    fs::canonicalize(path)
        .unwrap()
        .to_string_lossy()
        .into_owned()
}

fn list_output(displays: &[&str]) -> String {
    let mut out = String::new();
    for display in displays {
        out.push_str(&format!("    echo '    {display}'\n"));
    }
    out
}

fn runner_body(list_lines: &str, exec_snippet: &str, mode_file: Option<&Path>) -> String {
    let mode_prelude = mode_file
        .map(|path| {
            format!(
                "MODE_FILE=\"{}\"\nexport MODE_FILE\n",
                path.display()
            )
        })
        .unwrap_or_default();
    format!(
        r#"{mode_prelude}if [ "$1" = "test" ]; then
  project=$2
  framework=""
  list=0
  filter=""
  results=""
  logger=""
  shift 2
  while [ $# -gt 0 ]; do
    case "$1" in
      --framework) framework=$2; shift 2;;
      --configuration) shift 2;;
      --list-tests) list=1; shift;;
      --filter) filter=$2; shift 2;;
      --results-directory) results=$2; shift 2;;
      --logger) logger=$2; shift 2;;
      *) shift;;
    esac
  done
  if [ "$list" = "1" ]; then
    echo "The following Tests are available:"
    {list_lines}
    exit 0
  fi
  printf 'RUN project=%s framework=%s filter=%s results=%s logger=%s\n' "$project" "$framework" "$filter" "$results" "$logger" >> "$LOG"
  mkdir -p "$results"
  trx="$results/${{logger#trx;LogFileName=}}"
  {exec_snippet}
  exit 0
fi
exit 0
"#,
        mode_prelude = mode_prelude,
        list_lines = list_lines,
        exec_snippet = exec_snippet,
    )
}

struct Harness {
    root: TempRoot,
    workspace: PathBuf,
    storage: PathBuf,
    log: PathBuf,
    script_dir: PathBuf,
    _path_guard: PathGuard,
}

impl Harness {
    fn new(label: &str, list_lines: &str, exec_snippet: &str, mode_file: Option<&Path>) -> Self {
        let root = TempRoot::new(label);
        let workspace = root.path().join("workspace");
        let storage = root.path().join("storage");
        let script_dir = root.path().join("bin");
        let log = root.path().join("dotnet.log");
        fs::create_dir_all(&workspace).unwrap();
        fs::create_dir_all(&storage).unwrap();
        fs::create_dir_all(&script_dir).unwrap();
        write(&log, "");
        let body = runner_body(list_lines, exec_snippet, mode_file);
        let script = format!(
            "#!/bin/sh\nLOG=\"{log}\"\nprintf '%s\\n' \"$*\" >> \"$LOG\"\nif [ \"$1\" = \"--list-sdks\" ]; then\n  echo \"8.0.100 [/sdk]\"\n  exit 0\nfi\nif [ \"$1\" = \"--version\" ]; then\n  echo \"8.0.100\"\n  exit 0\nfi\n{body}\n",
            log = log.display(),
            body = body,
        );
        let script_path = script_dir.join("dotnet");
        fs::write(&script_path, script).unwrap();
        fs::set_permissions(&script_path, fs::Permissions::from_mode(0o755)).unwrap();
        let path_guard = PathGuard::prepend(&script_dir);
        Self {
            root,
            workspace,
            storage,
            log,
            script_dir,
            _path_guard: path_guard,
        }
    }

    fn path(&self) -> &Path {
        self.root.path()
    }

    fn workspace(&self) -> &Path {
        &self.workspace
    }

    fn log_text(&self) -> String {
        fs::read_to_string(&self.log).unwrap_or_default()
    }

    fn project(&self, relative: &str, body: &str) -> PathBuf {
        let path = self.workspace.join(relative);
        write(&path, body);
        path
    }

    fn tools(&self) -> Arc<WorkspaceTools> {
        WorkspaceTools::new(
            self.workspace.to_string_lossy().into_owned(),
            self.storage.to_string_lossy().into_owned(),
        )
    }
}

struct EventRecorder {
    events: Mutex<Vec<Event>>,
    changed: Condvar,
    subscription: AtomicU64,
}

impl EventRecorder {
    fn new() -> Arc<Self> {
        let recorder = Arc::new(Self {
            events: Mutex::new(Vec::new()),
            changed: Condvar::new(),
            subscription: AtomicU64::new(0),
        });
        let weak = Arc::downgrade(&recorder);
        let id = subscribe(move |event| {
            let Some(recorder) = weak.upgrade() else {
                return;
            };
            recorder
                .events
                .lock()
                .unwrap_or_else(|p| p.into_inner())
                .push(event.clone());
            recorder.changed.notify_all();
        });
        recorder.subscription.store(id, Ordering::Relaxed);
        recorder
    }

    fn events(&self) -> Vec<Event> {
        self.events
            .lock()
            .unwrap_or_else(|p| p.into_inner())
            .clone()
    }

    fn wait_for(&self, timeout: Duration, predicate: impl Fn(&[Event]) -> bool) {
        let deadline = Instant::now() + timeout;
        let mut events = self.events.lock().unwrap_or_else(|p| p.into_inner());
        while !predicate(&events) {
            let now = Instant::now();
            if now >= deadline {
                panic!("timed out waiting for events; saw {events:?}");
            }
            let (guard, _) = self
                .changed
                .wait_timeout(events, deadline.saturating_duration_since(now))
                .unwrap_or_else(|p| p.into_inner());
            events = guard;
        }
    }
}

impl Drop for EventRecorder {
    fn drop(&mut self) {
        unsubscribe(self.subscription.load(Ordering::Relaxed));
    }
}

fn project_xml(frameworks: &str, package: &str) -> String {
    format!(
        r#"<Project Sdk="Microsoft.NET.Sdk">
  <PropertyGroup>
    <TargetFrameworks>{frameworks}</TargetFrameworks>
  </PropertyGroup>
  <ItemGroup>
    <PackageReference Include="{package}" Version="2.9.0" />
  </ItemGroup>
</Project>
"#
    )
}

fn discover(tools: &WorkspaceTools, workspace: &Path, project: &Path) -> TestDiscoverySnapshot {
    let request = TestDiscoveryRequest {
        targets: vec![TestDiscoveryTarget {
            target_id: canonical_string(project),
            project_path: project.to_string_lossy().into_owned(),
            project_name: project
                .file_stem()
                .unwrap_or_default()
                .to_string_lossy()
                .into_owned(),
            framework: None,
        }],
        configuration: DotnetConfiguration::Debug,
        is_automatic: false,
    };
    let start = tools.test_start_discovery(request);
    assert!(start.started, "{start:?}");
    let deadline = Instant::now() + Duration::from_secs(5);
    loop {
        let snapshot = tools.test_get_discovery_snapshot();
        if matches!(
            snapshot.state,
            TestDiscoveryState::Ready | TestDiscoveryState::NoTests
        ) {
            return snapshot;
        }
        assert!(
            Instant::now() < deadline,
            "timed out waiting for discovery in {}; snapshot {snapshot:?}",
            workspace.display()
        );
        thread::sleep(Duration::from_millis(5));
    }
}

fn wait_run(tools: &WorkspaceTools, run_id: u64, timeout: Duration) -> TestRunSnapshot {
    let deadline = Instant::now() + timeout;
    loop {
        let snapshot = tools
            .test_get_run_snapshot(run_id)
            .expect("run snapshot exists");
        if matches!(
            snapshot.state,
            TestRunState::Completed | TestRunState::Failed | TestRunState::Cancelled
        ) {
            return snapshot;
        }
        if Instant::now() >= deadline {
            panic!("timed out waiting for run {run_id}; snapshot {snapshot:?}");
        }
        thread::sleep(Duration::from_millis(5));
    }
}

fn wait_run_until(
    tools: &WorkspaceTools,
    run_id: u64,
    timeout: Duration,
    predicate: impl Fn(&TestRunSnapshot) -> bool,
) -> TestRunSnapshot {
    let deadline = Instant::now() + timeout;
    loop {
        let snapshot = tools.test_get_run_snapshot(run_id).expect("run snapshot");
        if predicate(&snapshot) {
            return snapshot;
        }
        if Instant::now() >= deadline {
            panic!("timed out waiting for run {run_id}; snapshot {snapshot:?}");
        }
        thread::sleep(Duration::from_millis(5));
    }
}

fn result_for<'a>(snapshot: &'a TestRunSnapshot, display_suffix: &str) -> &'a TestCaseResult {
    snapshot
        .results
        .iter()
        .find(|result| result.display_name.ends_with(display_suffix))
        .unwrap_or_else(|| panic!("missing result {display_suffix} in {:?}", snapshot.results))
}

#[test]
fn single_run_uses_exact_equality_filter_and_emits_live_updates() {
    let displays = [
        "Harbor.Tests.CheckoutTests.Pay",
        "Harbor.Tests.CheckoutTests.PayWithCoupon",
    ];
    let list_lines = list_output(&displays);
    let exec = r#"
if [ "$filter" = "FullyQualifiedName=Harbor.Tests.CheckoutTests.Pay" ]; then
  echo "  Passed Harbor.Tests.CheckoutTests.Pay [12 ms]"
else
  echo "  Failed unexpected filter $filter"
fi
"#;
    let harness = Harness::new("single", &list_lines, exec, None);
    let project = harness.project("Harbor.Tests/Harbor.Tests.csproj", &project_xml("net8.0", "xunit"));
    let tools = harness.tools();
    assert!(tools.grant());
    let discovered = discover(&tools, harness.workspace(), &project);
    let pay = discovered
        .tests
        .iter()
        .find(|test| test.display_name == "Harbor.Tests.CheckoutTests.Pay")
        .unwrap()
        .clone();
    let recorder = EventRecorder::new();
    let start = tools.test_start_single_run(TestRunSingleRequest {
        test_id: pay.id.clone(),
        configuration: DotnetConfiguration::Release,
        allow_broadened_parameterized_run: false,
    });
    assert!(start.started, "{start:?}");
    assert_eq!(start.snapshot.unwrap().results.len(), 1);
    let completed = wait_run(&tools, start.run_id, Duration::from_secs(5));
    assert_eq!(completed.state, TestRunState::Completed);
    assert_eq!(completed.passed_count, 1);
    assert_eq!(completed.failed_count, 0);
    let result = &completed.results[0];
    assert_eq!(result.test_id, pay.id);
    assert_eq!(result.outcome, TestOutcomeKind::Passed);
    assert_eq!(result.duration_ms, Some(12));

    let log = harness.log_text();
    let run_line = log
        .lines()
        .find(|line| line.starts_with("test ") && line.contains("--filter"))
        .expect("run invocation");
    assert!(run_line.contains("--filter FullyQualifiedName=Harbor.Tests.CheckoutTests.Pay "));
    assert!(!run_line.contains('~'));
    assert!(!run_line.contains("PayWithCoupon"));
    assert!(run_line.contains("--configuration Release"));
    assert!(run_line.contains("--framework net8.0"));

    let latest = tools.test_get_latest_results();
    assert_eq!(latest.len(), 1);
    assert_eq!(latest[0].test_id, pay.id);
    assert_eq!(latest[0].outcome, TestOutcomeKind::Passed);

    recorder.wait_for(Duration::from_secs(1), |events| {
        events.iter().any(|event| {
            matches!(
                event,
                Event::TestRunUpdated(snapshot)
                    if snapshot.run_id == start.run_id
                        && snapshot.state == TestRunState::Completed
            )
        })
    });
    assert!(recorder.events().iter().any(|event| {
        matches!(
            event,
            Event::TestCaseUpdated(result)
                if result.test_id == pay.id && result.outcome == TestOutcomeKind::Passed
        )
    }));
}

#[test]
fn escapes_special_filter_characters_and_never_uses_contains() {
    let display = r"Harbor.Tests.OddTests.One&Two|Three!Four~Five=Six\Seven";
    let list_lines = format!("    echo '    {display}'\n");
    let harness = Harness::new("escape", &list_lines, "true\n", None);
    let project = harness.project("Odd.Tests/Odd.Tests.csproj", &project_xml("net8.0", "xunit"));
    let tools = harness.tools();
    assert!(tools.grant());
    let discovered = discover(&tools, harness.workspace(), &project);
    assert_eq!(discovered.tests.len(), 1);
    let test = discovered.tests[0].clone();
    assert_eq!(test.fully_qualified_name, display);
    let start = tools.test_start_single_run(TestRunSingleRequest {
        test_id: test.id,
        configuration: DotnetConfiguration::Debug,
        allow_broadened_parameterized_run: false,
    });
    assert!(start.started, "{start:?}");
    wait_run(&tools, start.run_id, Duration::from_secs(5));
    let log = harness.log_text();
    let expected = r"--filter FullyQualifiedName=Harbor.Tests.OddTests.One\&Two\|Three\!Four\~Five\=Six\\Seven ";
    assert!(log.contains(expected), "log was {log}");
    let run_line = log
        .lines()
        .find(|line| line.starts_with("test ") && line.contains("--filter"))
        .unwrap();
    assert!(!run_line.contains("FullyQualifiedName~"));
}

#[test]
fn ambiguous_parameterized_single_run_spawns_nothing_until_broadened() {
    let displays = [
        "Harbor.Tests.CheckoutTests.CalculatesSalesTax(100, 8, 108)",
        "Harbor.Tests.CheckoutTests.CalculatesSalesTax(200, 8, 216)",
    ];
    let list_lines = list_output(&displays);
    let exec = r#"
echo "  Passed Harbor.Tests.CheckoutTests.CalculatesSalesTax(100, 8, 108) [3 ms]"
echo "  Passed Harbor.Tests.CheckoutTests.CalculatesSalesTax(200, 8, 216) [4 ms]"
"#;
    let harness = Harness::new("ambiguous", &list_lines, exec, None);
    let project = harness.project(
        "Harbor.Tests/Harbor.Tests.csproj",
        &project_xml("net8.0", "xunit"),
    );
    let tools = harness.tools();
    assert!(tools.grant());
    let discovered = discover(&tools, harness.workspace(), &project);
    assert_eq!(discovered.tests.len(), 2);
    let selected = discovered
        .tests
        .iter()
        .find(|test| test.display_name.contains("100, 8, 108"))
        .unwrap()
        .clone();
    let denied = tools.test_start_single_run(TestRunSingleRequest {
        test_id: selected.id.clone(),
        configuration: DotnetConfiguration::Debug,
        allow_broadened_parameterized_run: false,
    });
    assert!(!denied.started);
    assert_eq!(denied.run_id, 0);
    let ambiguity = denied.ambiguity.expect("ambiguity payload");
    assert_eq!(ambiguity.selected_test_id, selected.id);
    assert_eq!(ambiguity.selected_display_name, selected.display_name);
    assert_eq!(ambiguity.method_name, "CalculatesSalesTax");
    assert_eq!(ambiguity.runner, TestRunnerKind::XUnit);
    assert_eq!(ambiguity.matching_test_ids.len(), 2);
    assert_eq!(ambiguity.matching_display_names.len(), 2);
    assert!(!ambiguity.explanation.is_empty());
    assert_eq!(harness.log_text().matches("RUN ").count(), 0);

    let allowed = tools.test_start_single_run(TestRunSingleRequest {
        test_id: selected.id.clone(),
        configuration: DotnetConfiguration::Debug,
        allow_broadened_parameterized_run: true,
    });
    assert!(allowed.started, "{allowed:?}");
    assert_eq!(allowed.snapshot.as_ref().unwrap().results.len(), 2);
    let completed = wait_run(&tools, allowed.run_id, Duration::from_secs(5));
    assert_eq!(completed.state, TestRunState::Completed);
    assert_eq!(completed.passed_count, 2);
    assert_eq!(completed.results.len(), 2);
    let log = harness.log_text();
    let run_line = log
        .lines()
        .find(|line| line.starts_with("test ") && line.contains("--filter"))
        .unwrap();
    assert!(run_line.contains(
        "--filter FullyQualifiedName=Harbor.Tests.CheckoutTests.CalculatesSalesTax "
    ));
    assert!(run_line.contains("--framework net8.0"));
    assert_eq!(
        log.lines()
            .filter(|line| line.starts_with("test ") && line.contains("--filter"))
            .count(),
        1
    );
}

#[test]
fn group_run_snapshots_cases_at_request_and_scopes_class_and_project() {
    let mode_file = "MODE_FILE";
    let list_body = r#"
if [ "$1" = "test" ]; then
  project=$2
  list=0
  filter=""
  shift 2
  while [ $# -gt 0 ]; do
    case "$1" in
      --list-tests) list=1; shift;;
      --filter) filter=$2; shift 2;;
      --framework|--configuration|--results-directory|--logger) shift 2;;
      *) shift;;
    esac
  done
  if [ "$list" = "1" ]; then
    mode=$(cat "$MODE_FILE" 2>/dev/null || echo initial)
    echo "The following Tests are available:"
    case "${project##*/}" in
      A.Tests.csproj)
        echo "    A.Tests.CheckoutTests.Pay"
        echo "    A.Tests.CheckoutTests.Refund"
        echo "    A.Tests.OtherTests.Ping"
        if [ "$mode" = "expanded" ]; then
          echo "    A.Tests.CheckoutTests.NewTest"
        fi
        ;;
      B.Tests.csproj)
        echo "    B.Tests.CheckoutTests.Pay"
        echo "    B.Tests.CartTests.Total"
        ;;
    esac
    exit 0
  fi
  case "$project" in
    */A.Tests.csproj) ;;
    */B.Tests.csproj) ;;
  esac
  case "$filter" in
    *A.Tests.CheckoutTests.Pay*|*A.Tests.CheckoutTests.Refund*) sleep 0.25 ;;
  esac
  case "$filter" in
    *A.Tests.CheckoutTests.Pay*) echo "  Passed A.Tests.CheckoutTests.Pay [1 ms]" ;;
  esac
  case "$filter" in
    *A.Tests.CheckoutTests.Refund*) echo "  Passed A.Tests.CheckoutTests.Refund [1 ms]" ;;
  esac
  case "$filter" in
    *A.Tests.OtherTests.Ping*) echo "  Passed A.Tests.OtherTests.Ping [1 ms]" ;;
  esac
  case "$filter" in
    *B.Tests.CheckoutTests.Pay*) echo "  Passed B.Tests.CheckoutTests.Pay [1 ms]" ;;
  esac
  case "$filter" in
    *B.Tests.CartTests.Total*) echo "  Passed B.Tests.CartTests.Total [1 ms]" ;;
  esac
  exit 0
fi
"#;
    let _ = mode_file;
    let harness = Harness::new("groups", "", "", None);
    let mode_file_path = harness.path().join("mode");
    write(&mode_file_path, "initial");
    let script_path = harness.script_dir.join("dotnet");
    let log = harness.log.clone();
    let script = format!(
        "#!/bin/sh\nLOG=\"{log}\"\nMODE_FILE=\"{mode}\"\nexport MODE_FILE\nprintf '%s\\n' \"$*\" >> \"$LOG\"\nif [ \"$1\" = \"--list-sdks\" ]; then\n  echo \"8.0.100 [/sdk]\"\n  exit 0\nfi\nif [ \"$1\" = \"--version\" ]; then\n  echo \"8.0.100\"\n  exit 0\nfi\n{list_body}\n",
        log = log.display(),
        mode = mode_file_path.display(),
        list_body = list_body,
    );
    fs::write(&script_path, script).unwrap();
    fs::set_permissions(&script_path, fs::Permissions::from_mode(0o755)).unwrap();

    let project_a = harness.project("A.Tests/A.Tests.csproj", &project_xml("net8.0", "xunit"));
    let project_b = harness.project("B.Tests/B.Tests.csproj", &project_xml("net8.0", "xunit"));
    let tools = harness.tools();
    assert!(tools.grant());
    let request = TestDiscoveryRequest {
        targets: vec![
            TestDiscoveryTarget {
                target_id: "a".into(),
                project_path: project_a.to_string_lossy().into_owned(),
                project_name: "A.Tests".into(),
                framework: Some("net8.0".into()),
            },
            TestDiscoveryTarget {
                target_id: "b".into(),
                project_path: project_b.to_string_lossy().into_owned(),
                project_name: "B.Tests".into(),
                framework: Some("net8.0".into()),
            },
        ],
        configuration: DotnetConfiguration::Debug,
        is_automatic: false,
    };
    assert!(tools.test_start_discovery(request).started);
    let deadline = Instant::now() + Duration::from_secs(5);
    let discovered = loop {
        let snapshot = tools.test_get_discovery_snapshot();
        if snapshot.state == TestDiscoveryState::Ready {
            break snapshot;
        }
        assert!(Instant::now() < deadline);
        thread::sleep(Duration::from_millis(5));
    };
    assert_eq!(discovered.tests.len(), 5);

    let class_start = tools.test_start_group_run(TestRunGroupRequest {
        kind: TestRunGroupKind::ClassGroup,
        project_path: Some(project_a.to_string_lossy().into_owned()),
        framework: Some("net8.0".into()),
        class_name: Some("CheckoutTests".into()),
        method_name: None,
        test_ids: Vec::new(),
        configuration: DotnetConfiguration::Debug,
    });
    assert!(class_start.started, "{class_start:?}");
    let initial_snapshot = class_start.snapshot.expect("initial group snapshot");
    assert_eq!(initial_snapshot.results.len(), 2);
    let initial_ids: Vec<String> = initial_snapshot
        .results
        .iter()
        .map(|result| result.test_id.clone())
        .collect();
    assert!(initial_snapshot
        .results
        .iter()
        .all(|result| result.outcome == TestOutcomeKind::Queued));

    // Refresh the tree while the group run is active: the active run must keep
    // exactly the cases it queued at request time.
    write(&mode_file_path, "expanded");
    let refresh = tools.test_start_discovery(TestDiscoveryRequest {
        targets: vec![TestDiscoveryTarget {
            target_id: "a".into(),
            project_path: project_a.to_string_lossy().into_owned(),
            project_name: "A.Tests".into(),
            framework: Some("net8.0".into()),
        }],
        configuration: DotnetConfiguration::Debug,
        is_automatic: false,
    });
    assert!(refresh.started);
    let deadline = Instant::now() + Duration::from_secs(5);
    loop {
        let snapshot = tools.test_get_discovery_snapshot();
        if snapshot.state == TestDiscoveryState::Ready
            && snapshot.tests.len() == 6
        {
            break;
        }
        assert!(Instant::now() < deadline);
        thread::sleep(Duration::from_millis(5));
    }
    let class_done = wait_run(&tools, class_start.run_id, Duration::from_secs(5));
    assert_eq!(class_done.results.len(), 2);
    let done_ids: Vec<String> = class_done
        .results
        .iter()
        .map(|result| result.test_id.clone())
        .collect();
    assert_eq!(done_ids, initial_ids);
    assert!(!class_done
        .results
        .iter()
        .any(|result| result.display_name.contains("NewTest")));
    assert_eq!(class_done.passed_count, 2);

    let class_run_line = harness
        .log_text()
        .lines()
        .filter(|line| line.starts_with("test ") && line.contains("--filter"))
        .find(|line| line.contains("A.Tests.csproj"))
        .unwrap()
        .to_string();
    assert!(class_run_line.contains("A.Tests.CheckoutTests.Pay"));
    assert!(class_run_line.contains("A.Tests.CheckoutTests.Refund"));
    assert!(!class_run_line.contains("OtherTests"));
    assert!(!class_run_line.contains("NewTest"));
    assert!(!class_run_line.contains("B.Tests"));

    let project_start = tools.test_start_group_run(TestRunGroupRequest {
        kind: TestRunGroupKind::ProjectGroup,
        project_path: Some(project_b.to_string_lossy().into_owned()),
        framework: None,
        class_name: None,
        method_name: None,
        test_ids: Vec::new(),
        configuration: DotnetConfiguration::Debug,
    });
    assert!(project_start.started, "{project_start:?}");
    let project_done = wait_run(&tools, project_start.run_id, Duration::from_secs(5));
    assert_eq!(project_done.results.len(), 2);
    assert!(project_done
        .results
        .iter()
        .all(|result| result.project_name == "B.Tests"));
    let project_run_line = harness
        .log_text()
        .lines()
        .filter(|line| line.starts_with("test ") && line.contains("--filter"))
        .find(|line| line.contains("B.Tests.csproj"))
        .unwrap()
        .to_string();
    assert!(project_run_line.contains("B.Tests.CheckoutTests.Pay"));
    assert!(project_run_line.contains("B.Tests.CartTests.Total"));
    assert!(!project_run_line.contains("A.Tests"));
}

#[test]
fn cancels_group_run_retaining_completed_outcomes_and_marking_unrun_not_run() {
    let displays = [
        "Harbor.Tests.CancelTests.A",
        "Harbor.Tests.CancelTests.B",
        "Harbor.Tests.CancelTests.C",
        "Harbor.Tests.CancelTests.D",
    ];
    let list_lines = list_output(&displays);
    let exec = r#"
echo "  Passed Harbor.Tests.CancelTests.A [5 ms]"
echo "  Failed Harbor.Tests.CancelTests.B [7 ms]"
sleep 30
"#;
    let harness = Harness::new("cancel", &list_lines, exec, None);
    let project = harness.project(
        "Harbor.Tests/Harbor.Tests.csproj",
        &project_xml("net8.0", "xunit"),
    );
    let tools = harness.tools();
    assert!(tools.grant());
    let discovered = discover(&tools, harness.workspace(), &project);
    assert_eq!(discovered.tests.len(), 4);
    let recorder = EventRecorder::new();
    let start = tools.test_start_group_run(TestRunGroupRequest {
        kind: TestRunGroupKind::ClassGroup,
        project_path: Some(project.to_string_lossy().into_owned()),
        framework: Some("net8.0".into()),
        class_name: Some("CancelTests".into()),
        method_name: None,
        test_ids: Vec::new(),
        configuration: DotnetConfiguration::Debug,
    });
    assert!(start.started, "{start:?}");
    wait_run_until(
        &tools,
        start.run_id,
        Duration::from_secs(5),
        |snapshot| snapshot.passed_count == 1 && snapshot.failed_count == 1,
    );
    let cancel_started = Instant::now();
    tools.test_cancel_run(start.run_id);
    let cancelled = wait_run(&tools, start.run_id, Duration::from_secs(3));
    assert!(cancel_started.elapsed() < Duration::from_secs(3));
    assert_eq!(cancelled.state, TestRunState::Cancelled);
    assert_eq!(cancelled.passed_count, 1);
    assert_eq!(cancelled.failed_count, 1);
    assert_eq!(cancelled.skipped_count, 0);
    assert_eq!(cancelled.running_count, 0);
    assert_eq!(cancelled.queued_count, 0);
    assert_eq!(cancelled.not_run_count, 2);
    assert_eq!(
        result_for(&cancelled, ".A").outcome,
        TestOutcomeKind::Passed
    );
    assert_eq!(
        result_for(&cancelled, ".B").outcome,
        TestOutcomeKind::Failed
    );
    assert_eq!(
        result_for(&cancelled, ".C").outcome,
        TestOutcomeKind::NotRun
    );
    assert_eq!(
        result_for(&cancelled, ".D").outcome,
        TestOutcomeKind::NotRun
    );
    assert_eq!(cancelled.results.len(), 4);
    assert_eq!(
        tools.test_get_run_snapshot(start.run_id),
        Some(cancelled.clone())
    );
    let latest = tools.test_get_latest_results();
    let by_suffix = |suffix: &str| {
        latest
            .iter()
            .find(|result| result.display_name.ends_with(suffix))
            .unwrap()
            .outcome
            .clone()
    };
    assert_eq!(by_suffix(".A"), TestOutcomeKind::Passed);
    assert_eq!(by_suffix(".B"), TestOutcomeKind::Failed);
    assert_eq!(by_suffix(".C"), TestOutcomeKind::NotRun);
    assert_eq!(by_suffix(".D"), TestOutcomeKind::NotRun);
    recorder.wait_for(Duration::from_secs(1), |events| {
        events.iter().any(|event| {
            matches!(
                event,
                Event::TestRunUpdated(snapshot)
                    if snapshot.run_id == start.run_id
                        && snapshot.state == TestRunState::Cancelled
                        && snapshot.not_run_count == 2
            )
        })
    });
}

#[test]
fn parses_trx_failure_details_skips_and_cleans_temp_directory() {
    let displays = [
        "Harbor.Tests.ResultTests.Fails",
        "Harbor.Tests.ResultTests.Passes",
        "Harbor.Tests.ResultTests.Skips",
    ];
    let list_lines = list_output(&displays);
    let exec = r#"
echo "  Passed Harbor.Tests.ResultTests.Passes [99 ms]"
echo "  Failed Harbor.Tests.ResultTests.Fails [44 ms]"
echo "  Skipped Harbor.Tests.ResultTests.Skips [1 ms]"
sleep 0.05
cat > "$trx" <<'EOF'
<?xml version="1.0" encoding="utf-8"?>
<TestRun xmlns="http://microsoft.com/schemas/VisualStudio/TeamTest/2010">
  <Results>
    <UnitTestResult testName="Harbor.Tests.ResultTests.Fails" outcome="Failed" duration="00:00:00.0123456" testId="id-fails">
      <Output>
        <StdOut>failure stdout</StdOut>
        <StdErr>failure stderr</StdErr>
        <ErrorInfo>
          <Message>Assert.Equal() Failure: Values differ
Expected: 108
Actual:   107</Message>
          <StackTrace>   at Harbor.Tests.ResultTests.Fails() in /workspace/src/ResultTests.cs:line 42
   at System.RuntimeMethodHandle.InvokeMethod(Object target)</StackTrace>
        </ErrorInfo>
      </Output>
    </UnitTestResult>
    <UnitTestResult testName="Harbor.Tests.ResultTests.Passes" outcome="Passed" duration="00:00:00.0150000" testId="id-passes" />
    <UnitTestResult testName="Harbor.Tests.ResultTests.Skips" outcome="NotExecuted" duration="00:00:00.0010000" testId="id-skips">
      <Output>
        <StdOut>Skip because environment</StdOut>
      </Output>
    </UnitTestResult>
  </Results>
  <TestDefinitions>
    <UnitTest name="Fails" id="id-fails">
      <TestMethod codeBase="/tmp/Tests.dll" className="Harbor.Tests.ResultTests" name="Fails" />
    </UnitTest>
    <UnitTest name="Passes" id="id-passes">
      <TestMethod codeBase="/tmp/Tests.dll" className="Harbor.Tests.ResultTests" name="Passes" />
    </UnitTest>
    <UnitTest name="Skips" id="id-skips">
      <TestMethod codeBase="/tmp/Tests.dll" className="Harbor.Tests.ResultTests" name="Skips" />
    </UnitTest>
  </TestDefinitions>
</TestRun>
EOF
exit 1
"#;
    let harness = Harness::new("trx", &list_lines, exec, None);
    let project = harness.project(
        "Harbor.Tests/Harbor.Tests.csproj",
        &project_xml("net8.0", "xunit"),
    );
    let tools = harness.tools();
    assert!(tools.grant());
    let discovered = discover(&tools, harness.workspace(), &project);
    assert_eq!(discovered.tests.len(), 3);
    let recorder = EventRecorder::new();
    let start = tools.test_start_group_run(TestRunGroupRequest {
        kind: TestRunGroupKind::AllTargets,
        project_path: None,
        framework: None,
        class_name: None,
        method_name: None,
        test_ids: Vec::new(),
        configuration: DotnetConfiguration::Debug,
    });
    assert!(start.started, "{start:?}");
    let completed = wait_run(&tools, start.run_id, Duration::from_secs(5));
    assert_eq!(completed.state, TestRunState::Completed);
    assert_eq!(completed.results.len(), 3);
    assert_eq!(completed.passed_count, 1);
    assert_eq!(completed.failed_count, 1);
    assert_eq!(completed.skipped_count, 1);
    assert_eq!(completed.running_count, 0);
    assert_eq!(completed.queued_count, 0);
    assert_eq!(completed.not_run_count, 0);

    let failed = result_for(&completed, ".Fails");
    assert_eq!(failed.outcome, TestOutcomeKind::Failed);
    assert_eq!(failed.duration_ms, Some(12));
    assert!(
        failed
            .error_message
            .as_deref()
            .unwrap_or("")
            .contains("Assert.Equal()")
    );
    assert_eq!(failed.expected.as_deref(), Some("108"));
    assert_eq!(failed.actual.as_deref(), Some("107"));
    assert_eq!(failed.stdout.as_deref(), Some("failure stdout"));
    assert_eq!(failed.stderr.as_deref(), Some("failure stderr"));
    assert_eq!(failed.stack_frames.len(), 2);
    let frame = &failed.stack_frames[0];
    assert_eq!(frame.file_path.as_deref(), Some("/workspace/src/ResultTests.cs"));
    assert_eq!(frame.file_name.as_deref(), Some("ResultTests.cs"));
    assert_eq!(frame.line, Some(42));
    assert!(frame.symbol.contains("ResultTests.Fails()"));
    let system_frame = &failed.stack_frames[1];
    assert_eq!(system_frame.file_path, None);
    assert_eq!(system_frame.line, None);
    assert!(system_frame.symbol.contains("System.RuntimeMethodHandle"));

    let passed = result_for(&completed, ".Passes");
    assert_eq!(passed.outcome, TestOutcomeKind::Passed);
    assert_eq!(passed.duration_ms, Some(15));
    let skipped = result_for(&completed, ".Skips");
    assert_eq!(skipped.outcome, TestOutcomeKind::Skipped);
    assert_eq!(skipped.skip_reason.as_deref(), Some("Skip because environment"));

    let run_line = harness
        .log_text()
        .lines()
        .find(|line| line.starts_with("RUN "))
        .unwrap()
        .to_string();
    let results_dir = run_line
        .split("results=")
        .nth(1)
        .unwrap()
        .split_whitespace()
        .next()
        .unwrap()
        .to_string();
    let deadline = Instant::now() + Duration::from_secs(2);
    while Path::new(&results_dir).exists() && Instant::now() < deadline {
        thread::sleep(Duration::from_millis(10));
    }
    assert!(!Path::new(&results_dir).exists(), "temp run dir should be cleaned");
    recorder.wait_for(Duration::from_secs(1), |events| {
        events.iter().any(|event| {
            matches!(
                event,
                Event::TestCaseUpdated(result)
                    if result.display_name.ends_with(".Fails")
                        && result.outcome == TestOutcomeKind::Failed
            )
        })
    });
}

#[test]
fn rerun_replaces_only_target_cases_and_late_older_run_updates_never_win() {
    let displays = [
        "Harbor.Tests.OrderTests.A",
        "Harbor.Tests.OrderTests.B",
        "Harbor.Tests.OrderTests.C",
    ];
    let list_lines = list_output(&displays);
    let exec = r#"
case "$filter" in
  *OrderTests.B*)
    sleep 0.35
    echo "  Failed Harbor.Tests.OrderTests.A [10 ms]"
    echo "  Passed Harbor.Tests.OrderTests.B [10 ms]"
    ;;
  *OrderTests.A*)
    echo "  Passed Harbor.Tests.OrderTests.A [5 ms]"
    ;;
esac
"#;
    let harness = Harness::new("order", &list_lines, exec, None);
    let project = harness.project(
        "Harbor.Tests/Harbor.Tests.csproj",
        &project_xml("net8.0", "xunit"),
    );
    let tools = harness.tools();
    assert!(tools.grant());
    let discovered = discover(&tools, harness.workspace(), &project);
    let id_for = |suffix: &str| {
        discovered
            .tests
            .iter()
            .find(|test| test.display_name.ends_with(suffix))
            .unwrap()
            .id
            .clone()
    };
    let id_a = id_for(".A");
    let id_b = id_for(".B");
    let run1 = tools.test_start_group_run(TestRunGroupRequest {
        kind: TestRunGroupKind::ExplicitList,
        project_path: None,
        framework: None,
        class_name: None,
        method_name: None,
        test_ids: vec![id_a.clone(), id_b.clone()],
        configuration: DotnetConfiguration::Debug,
    });
    assert!(run1.started, "{run1:?}");
    let run2 = tools.test_start_single_run(TestRunSingleRequest {
        test_id: id_a.clone(),
        configuration: DotnetConfiguration::Debug,
        allow_broadened_parameterized_run: false,
    });
    assert!(run2.started, "{run2:?}");
    assert!(run2.run_id > run1.run_id);
    let run2_done = wait_run(&tools, run2.run_id, Duration::from_secs(5));
    assert_eq!(run2_done.state, TestRunState::Completed);
    assert_eq!(result_for(&run2_done, ".A").outcome, TestOutcomeKind::Passed);
    let run1_done = wait_run(&tools, run1.run_id, Duration::from_secs(5));
    assert_eq!(run1_done.state, TestRunState::Completed);
    assert_eq!(result_for(&run1_done, ".A").outcome, TestOutcomeKind::Failed);
    assert_eq!(result_for(&run1_done, ".B").outcome, TestOutcomeKind::Passed);

    let latest = tools.test_get_latest_results();
    let latest_a = latest.iter().find(|r| r.test_id == id_a).unwrap();
    let latest_b = latest.iter().find(|r| r.test_id == id_b).unwrap();
    assert_eq!(latest_a.outcome, TestOutcomeKind::Passed);
    assert_eq!(latest_a.run_id, run2.run_id);
    assert_eq!(latest_b.outcome, TestOutcomeKind::Passed);
    assert_eq!(latest_b.run_id, run1.run_id);
}

#[test]
fn rerun_failed_selects_only_failed_tests_and_reports_unavailable_without_substitution() {
    let mode_file = "MODE_FILE";
    let list_body = r#"
if [ "$1" = "test" ]; then
  project=$2
  list=0
  filter=""
  shift 2
  while [ $# -gt 0 ]; do
    case "$1" in
      --list-tests) list=1; shift;;
      --filter) filter=$2; shift 2;;
      --framework|--configuration|--results-directory|--logger) shift 2;;
      *) shift;;
    esac
  done
  if [ "$list" = "1" ]; then
    mode=$(cat "$MODE_FILE" 2>/dev/null || echo initial)
    echo "The following Tests are available:"
    echo "    Harbor.Tests.RetryTests.A"
    echo "    Harbor.Tests.RetryTests.B"
    echo "    Harbor.Tests.RetryTests.C"
    if [ "$mode" = "refresh" ]; then
      echo "    Harbor.Tests.RetryTests.D2"
    else
      echo "    Harbor.Tests.RetryTests.D"
    fi
    exit 0
  fi
  printf 'RUN %s\n' "$filter" >> "$LOG"
  case "$filter" in
    *RetryTests.A*RetryTests.B*)
      echo "  Failed Harbor.Tests.RetryTests.A [8 ms]"
      echo "  Passed Harbor.Tests.RetryTests.B [2 ms]"
      echo "  Skipped Harbor.Tests.RetryTests.C [1 ms]"
      echo "  Failed Harbor.Tests.RetryTests.D [9 ms]"
      ;;
    *RetryTests.A*)
      echo "  Passed Harbor.Tests.RetryTests.A [3 ms]"
      ;;
    *RetryTests.D2*)
      echo "  Failed Harbor.Tests.RetryTests.D2 [4 ms]"
      ;;
  esac
  exit 0
fi
"#;
    let _ = mode_file;
    let harness = Harness::new("retry", "", "", None);
    let mode_path = harness.path().join("mode");
    write(&mode_path, "initial");
    let log = harness.log.clone();
    let script_path = harness.script_dir.join("dotnet");
    let script = format!(
        "#!/bin/sh\nLOG=\"{log}\"\nMODE_FILE=\"{mode}\"\nexport MODE_FILE\nprintf '%s\\n' \"$*\" >> \"$LOG\"\nif [ \"$1\" = \"--list-sdks\" ]; then\n  echo \"8.0.100 [/sdk]\"\n  exit 0\nfi\nif [ \"$1\" = \"--version\" ]; then\n  echo \"8.0.100\"\n  exit 0\nfi\n{list_body}\n",
        log = log.display(),
        mode = mode_path.display(),
        list_body = list_body,
    );
    fs::write(&script_path, script).unwrap();
    fs::set_permissions(&script_path, fs::Permissions::from_mode(0o755)).unwrap();

    let project = harness.project(
        "Harbor.Tests/Harbor.Tests.csproj",
        &project_xml("net8.0", "xunit"),
    );
    let tools = harness.tools();
    assert!(tools.grant());
    let initial = discover(&tools, harness.workspace(), &project);
    assert_eq!(initial.tests.len(), 4);
    let id_for = |snapshot: &TestDiscoverySnapshot, suffix: &str| {
        snapshot
            .tests
            .iter()
            .find(|test| test.display_name.ends_with(suffix))
            .unwrap()
            .id
            .clone()
    };
    let id_a = id_for(&initial, ".A");
    let id_b = id_for(&initial, ".B");
    let id_c = id_for(&initial, ".C");
    let id_d = id_for(&initial, ".D");

    let initial_run = tools.test_start_group_run(TestRunGroupRequest {
        kind: TestRunGroupKind::AllTargets,
        project_path: None,
        framework: None,
        class_name: None,
        method_name: None,
        test_ids: Vec::new(),
        configuration: DotnetConfiguration::Debug,
    });
    assert!(initial_run.started, "{initial_run:?}");
    let done = wait_run(&tools, initial_run.run_id, Duration::from_secs(5));
    assert_eq!(done.state, TestRunState::Completed);
    assert_eq!(done.failed_count, 2);
    assert_eq!(done.passed_count, 1);
    assert_eq!(done.skipped_count, 1);
    assert_eq!(result_for(&done, ".A").outcome, TestOutcomeKind::Failed);
    assert_eq!(result_for(&done, ".B").outcome, TestOutcomeKind::Passed);
    assert_eq!(result_for(&done, ".C").outcome, TestOutcomeKind::Skipped);
    assert_eq!(result_for(&done, ".D").outcome, TestOutcomeKind::Failed);
    let _ = (&id_a, &id_b, &id_c);

    // Visible scope that contains only non-failed tests starts no run.
    let runs_before = harness.log_text().matches("RUN ").count();
    let visible = tools.test_rerun_failed(TestRerunFailedRequest {
        project_path: None,
        framework: None,
        class_name: None,
        visible_test_ids: vec![id_b.clone(), id_c.clone()],
        configuration: DotnetConfiguration::Debug,
    });
    assert!(!visible.started);
    assert_eq!(harness.log_text().matches("RUN ").count(), runs_before);

    // Refresh discovery: D disappears and a similarly named D2 appears.
    write(&mode_path, "refresh");
    let refreshed = discover(&tools, harness.workspace(), &project);
    assert_eq!(refreshed.tests.len(), 4);
    assert!(!refreshed.tests.iter().any(|test| test.id == id_d));
    let new_d2 = refreshed
        .tests
        .iter()
        .find(|test| test.display_name.ends_with("RetryTests.D2"))
        .unwrap()
        .id
        .clone();
    assert_ne!(new_d2, id_d);

    let retry = tools.test_rerun_failed(TestRerunFailedRequest {
        project_path: Some(project.to_string_lossy().into_owned()),
        framework: Some("net8.0".into()),
        class_name: None,
        visible_test_ids: Vec::new(),
        configuration: DotnetConfiguration::Debug,
    });
    assert!(retry.started, "{retry:?}");
    assert_eq!(retry.unavailable_test_ids, vec![id_d.clone()]);
    assert_eq!(
        retry.unavailable_display_names,
        vec!["Harbor.Tests.RetryTests.D".to_string()]
    );
    let retry_snapshot = retry.snapshot.as_ref().unwrap();
    assert_eq!(retry_snapshot.results.len(), 1);
    assert_eq!(retry_snapshot.results[0].test_id, id_a);
    let retry_done = wait_run(&tools, retry.run_id, Duration::from_secs(5));
    assert_eq!(retry_done.state, TestRunState::Completed);
    assert_eq!(retry_done.passed_count, 1);
    assert_eq!(retry_done.results.len(), 1);
    assert_eq!(retry_done.results[0].outcome, TestOutcomeKind::Passed);
    let latest_after = tools.test_get_latest_results();
    assert_eq!(
        latest_after
            .iter()
            .find(|result| result.test_id == id_a)
            .unwrap()
            .outcome,
        TestOutcomeKind::Passed
    );
    assert_eq!(
        latest_after
            .iter()
            .find(|result| result.test_id == id_d)
            .unwrap()
            .outcome,
        TestOutcomeKind::Failed
    );
    let run_lines: Vec<String> = harness
        .log_text()
        .lines()
        .filter(|line| line.starts_with("RUN "))
        .map(str::to_string)
        .collect();
    let retry_line = run_lines
        .iter()
        .find(|line| line.contains("RetryTests.A") && !line.contains("RetryTests.B"))
        .expect("retry run line");
    assert!(!retry_line.contains("RetryTests.D"));
    assert!(!retry_line.contains("RetryTests.D2"));
    assert!(!retry_line.contains("RetryTests.B"));
    assert!(!retry_line.contains("RetryTests.C"));

    // The retried test passed, and D remains unavailable; no runnable failures remain.
    let runs_after_retry = harness.log_text().matches("RUN ").count();
    let second = tools.test_rerun_failed(TestRerunFailedRequest {
        project_path: None,
        framework: None,
        class_name: None,
        visible_test_ids: Vec::new(),
        configuration: DotnetConfiguration::Debug,
    });
    assert!(!second.started);
    assert_eq!(second.unavailable_test_ids, vec![id_d.clone()]);
    assert_eq!(harness.log_text().matches("RUN ").count(), runs_after_retry);
}

#[test]
fn runs_syntax_detected_method_before_discovery_with_exact_filter() {
    let exec = r#"
if [ "$filter" = "FullyQualifiedName=Harbor.Tests.SyntaxTests.SyntaxDetected" ]; then
  echo "  Passed Harbor.Tests.SyntaxTests.SyntaxDetected [9 ms]"
else
  echo "  Failed unexpected filter $filter"
fi
"#;
    let harness = Harness::new("syntax", "", exec, None);
    let project = harness.project(
        "Harbor.Tests/Harbor.Tests.csproj",
        &project_xml("net8.0", "xunit"),
    );
    let tools = harness.tools();
    assert!(tools.grant());
    let start = tools.test_start_group_run(TestRunGroupRequest {
        kind: TestRunGroupKind::MethodGroup,
        project_path: Some(project.to_string_lossy().into_owned()),
        framework: Some("net8.0".into()),
        class_name: Some("Harbor.Tests.SyntaxTests".into()),
        method_name: Some("SyntaxDetected".into()),
        test_ids: Vec::new(),
        configuration: DotnetConfiguration::Debug,
    });
    assert!(start.started, "{start:?}");
    let completed = wait_run(&tools, start.run_id, Duration::from_secs(5));
    assert_eq!(completed.state, TestRunState::Completed);
    assert_eq!(completed.passed_count, 1);
    assert_eq!(completed.results.len(), 1);
    assert_eq!(
        completed.results[0].display_name,
        "Harbor.Tests.SyntaxTests.SyntaxDetected"
    );
    assert_eq!(completed.results[0].outcome, TestOutcomeKind::Passed);
    let log = harness.log_text();
    let run_line = log
        .lines()
        .find(|line| line.starts_with("test ") && line.contains("--filter"))
        .expect("run invocation");
    assert!(run_line.contains(
        "--filter FullyQualifiedName=Harbor.Tests.SyntaxTests.SyntaxDetected "
    ));
    assert!(run_line.contains("--framework net8.0"));
    assert!(!log.contains("test ") || !log.lines().any(|line| line.contains("--list-tests")));
}

#[test]
fn untrusted_workspace_rejects_runs_without_spawning() {
    let list_lines = list_output(&["Harbor.Tests.CheckoutTests.Pay"]);
    let harness = Harness::new("untrusted", &list_lines, "true\n", None);
    let project = harness.project(
        "Harbor.Tests/Harbor.Tests.csproj",
        &project_xml("net8.0", "xunit"),
    );
    let tools = harness.tools();
    let single = tools.test_start_single_run(TestRunSingleRequest {
        test_id: "some-test".into(),
        configuration: DotnetConfiguration::Debug,
        allow_broadened_parameterized_run: false,
    });
    assert!(!single.started);
    assert!(
        single
            .rejection_reason
            .as_deref()
            .unwrap_or("")
            .to_lowercase()
            .contains("trust")
    );
    let group = tools.test_start_group_run(TestRunGroupRequest {
        kind: TestRunGroupKind::AllTargets,
        project_path: Some(project.to_string_lossy().into_owned()),
        framework: None,
        class_name: None,
        method_name: None,
        test_ids: Vec::new(),
        configuration: DotnetConfiguration::Debug,
    });
    assert!(!group.started);
    assert!(harness.log_text().trim().is_empty());
}
