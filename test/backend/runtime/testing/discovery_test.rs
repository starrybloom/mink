// Tests for testing::discovery (#107 discover tests, #109 cache/auto gating).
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
            "mink-test-discovery-{label}-{}-{id}",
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

fn install_fake_dotnet(
    script_dir: &Path,
    log: &Path,
    sdk_output: &str,
    version_output: &str,
    body: &str,
) {
    fs::create_dir_all(script_dir).expect("create script dir");
    let script = format!(
        "#!/bin/sh\nLOG=\"{log}\"\nprintf '%s\\n' \"$*\" >> \"$LOG\"\nif [ \"$1\" = \"--list-sdks\" ]; then\n  printf '%s\\n' \"{sdk_output}\"\n  exit 0\nfi\nif [ \"$1\" = \"--version\" ]; then\n  printf '%s\\n' \"{version_output}\"\n  exit 0\nfi\n{body}\n",
        log = log.display(),
        sdk_output = sdk_output,
        version_output = version_output,
    );
    let path = script_dir.join("dotnet");
    fs::write(&path, script).expect("write fake dotnet");
    fs::set_permissions(&path, fs::Permissions::from_mode(0o755)).expect("chmod");
}

struct Harness {
    root: TempRoot,
    workspace: PathBuf,
    storage: PathBuf,
    log: PathBuf,
    path_guard: PathGuard,
    script_dir: PathBuf,
}

impl Harness {
    fn new(label: &str, sdk_output: &str, version_output: &str, body: &str) -> Self {
        let root = TempRoot::new(label);
        let workspace = root.path().join("workspace");
        let storage = root.path().join("storage");
        let script_dir = root.path().join("bin");
        let log = root.path().join("dotnet.log");
        fs::create_dir_all(&workspace).expect("workspace");
        fs::create_dir_all(&storage).expect("storage");
        write(&log, "");
        install_fake_dotnet(&script_dir, &log, sdk_output, version_output, body);
        let path_guard = PathGuard::prepend(&script_dir);
        Self {
            root,
            workspace,
            storage,
            log,
            path_guard,
            script_dir,
        }
    }

    fn path(&self) -> &Path {
        self.root.path()
    }

    fn storage(&self) -> &Path {
        &self.storage
    }

    fn tools(&self) -> Arc<WorkspaceTools> {
        WorkspaceTools::new(
            self.workspace.to_string_lossy().into_owned(),
            self.storage.to_string_lossy().into_owned(),
        )
    }

    fn log_text(&self) -> String {
        fs::read_to_string(&self.log).unwrap_or_default()
    }

    fn clear_log(&self) {
        write(&self.log, "");
    }

    fn project(&self, relative: &str, body: &str) -> PathBuf {
        let path = self.workspace.join(relative);
        write(&path, body);
        path
    }
}

impl Drop for Harness {
    fn drop(&mut self) {
        let _ = &self.path_guard;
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
        let mut events = self
            .events
            .lock()
            .unwrap_or_else(|p| p.into_inner());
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

fn wait_discovery(
    tools: &WorkspaceTools,
    timeout: Duration,
    predicate: impl Fn(&TestDiscoverySnapshot) -> bool,
) -> TestDiscoverySnapshot {
    let deadline = Instant::now() + timeout;
    loop {
        let snapshot = tools.test_get_discovery_snapshot();
        if predicate(&snapshot) {
            return snapshot;
        }
        if Instant::now() >= deadline {
            panic!("timed out waiting for discovery; snapshot: {snapshot:?}");
        }
        thread::sleep(Duration::from_millis(5));
    }
}

fn discovery_request(
    project: &Path,
    framework: Option<&str>,
) -> TestDiscoveryRequest {
    let project_name = project
        .file_stem()
        .unwrap_or_default()
        .to_string_lossy()
        .into_owned();
    TestDiscoveryRequest {
        targets: vec![TestDiscoveryTarget {
            target_id: canonical_string(project),
            project_path: project.to_string_lossy().into_owned(),
            project_name,
            framework: framework.map(str::to_string),
        }],
        configuration: DotnetConfiguration::Debug,
        is_automatic: false,
    }
}

fn xunit_project_xml(frameworks: &str) -> String {
    format!(
        r#"<Project Sdk="Microsoft.NET.Sdk">
  <PropertyGroup>
    <TargetFrameworks>{frameworks}</TargetFrameworks>
  </PropertyGroup>
  <ItemGroup>
    <PackageReference Include="xunit" Version="2.9.0" />
    <PackageReference Include="Microsoft.NET.Test.Sdk" Version="17.10.0" />
  </ItemGroup>
</Project>
"#
    )
}

const LIST_BODY: &str = r#"
if [ "$1" = "test" ]; then
  project=$2
  framework=""
  list=0
  shift 2
  while [ $# -gt 0 ]; do
    case "$1" in
      --framework) framework=$2; shift 2;;
      --list-tests) list=1; shift;;
      --configuration) shift 2;;
      --filter) echo "RUN $2" >> "$LOG"; shift 2;;
      --results-directory) shift 2;;
      --logger) shift 2;;
      *) shift;;
    esac
  done
  if [ "$list" = "1" ]; then
    printf 'LIST %s %s\n' "$project" "$framework" >> "$LOG"
    echo "The following Tests are available:"
    echo "    Harbor.Tests.CheckoutTests.Pay"
    echo "    Harbor.Tests.CheckoutTests.PayWithCoupon"
    echo "    Harbor.Tests.CheckoutTests.CalculatesSalesTax(100, 8, 108)"
    echo "    Harbor.Tests.CheckoutTests.CalculatesSalesTax(200, 8, 216)"
    exit 0
  fi
  exit 0
fi
exit 2
"#;

#[test]
fn discovers_multi_target_tests_with_runner_identity_distinct_ids_and_no_duplicates() {
    let harness = Harness::new("multi", "9.0.100 [/sdk]", "9.0.100", LIST_BODY);
    let project = harness.project("Harbor.Tests/Harbor.Tests.csproj", &xunit_project_xml("net8.0;net9.0"));
    let tools = harness.tools();
    assert!(tools.grant());
    let recorder = EventRecorder::new();
    let start = tools.test_start_discovery(discovery_request(&project, None));
    assert!(start.started);
    let initial = start.snapshot.expect("initial snapshot");
    assert_eq!(initial.state, TestDiscoveryState::Discovering);
    assert_eq!(initial.completed_targets, 0);
    assert_eq!(initial.total_targets, 2);
    assert_eq!(initial.executed_count, 0);
    assert_eq!(
        initial.current_project.as_deref(),
        Some("Harbor.Tests")
    );

    let ready = wait_discovery(&tools, Duration::from_secs(5), |snapshot| {
        snapshot.state == TestDiscoveryState::Ready
    });
    assert_eq!(ready.tests.len(), 8);
    assert_eq!(ready.completed_targets, 2);
    assert_eq!(ready.total_targets, 2);
    assert_eq!(ready.executed_count, 0);
    assert!(!ready.is_stale);
    assert!(!ready.is_unverified_cache);
    assert!(ready.last_succeeded_timestamp_ms.is_some());

    let pay_net8 = ready
        .tests
        .iter()
        .find(|t| t.framework == "net8.0" && t.display_name.ends_with("CheckoutTests.Pay"))
        .expect("pay net8");
    let pay_net9 = ready
        .tests
        .iter()
        .find(|t| t.framework == "net9.0" && t.display_name.ends_with("CheckoutTests.Pay"))
        .expect("pay net9");
    assert_ne!(pay_net8.id, pay_net9.id);
    assert_eq!(pay_net8.runner, TestRunnerKind::XUnit);
    assert_eq!(pay_net8.project_name, "Harbor.Tests");
    assert_eq!(pay_net8.project_path, canonical_string(&project));
    assert_eq!(pay_net8.fully_qualified_name, "Harbor.Tests.CheckoutTests.Pay");
    assert_eq!(pay_net8.display_name, "Harbor.Tests.CheckoutTests.Pay");
    assert!(!pay_net8.is_parameterized);
    assert_eq!(pay_net8.method_name, "Pay");
    assert_eq!(pay_net8.class_name, "Harbor.Tests.CheckoutTests");

    let calc_rows: Vec<&TestCaseIdentity> = ready
        .tests
        .iter()
        .filter(|t| t.framework == "net8.0" && t.method_name == "CalculatesSalesTax")
        .collect();
    assert_eq!(calc_rows.len(), 2);
    for row in &calc_rows {
        assert!(row.is_parameterized);
        assert_eq!(row.class_name, "Harbor.Tests.CheckoutTests");
        assert_eq!(
            row.parameter_group_key,
            format!(
                "{}|net8.0|Harbor.Tests.CheckoutTests|CalculatesSalesTax",
                canonical_string(&project)
            )
        );
    }
    assert_eq!(calc_rows[0].parameter_group_key, calc_rows[1].parameter_group_key);
    assert_ne!(calc_rows[0].id, calc_rows[1].id);
    assert!(calc_rows[0].display_name.contains("(100, 8, 108)"));
    assert!(calc_rows[1].display_name.contains("(200, 8, 216)"));

    let log = harness.log_text();
    assert_eq!(log.matches("LIST ").count(), 2);
    assert!(!log.contains("RUN "));
    assert!(!log.contains("--filter"));
    assert!(log.contains("--list-tests"));
    assert!(log.contains("--configuration Debug"));
    assert!(log.contains("--framework net8.0"));
    assert!(log.contains("--framework net9.0"));
    recorder.wait_for(Duration::from_secs(1), |events| {
        events.iter().any(|event| {
            matches!(
                event,
                Event::TestDiscoveryUpdated(snapshot)
                    if snapshot.state == TestDiscoveryState::Ready
            )
        })
    });
    let discovery_events: Vec<TestDiscoverySnapshot> = recorder
        .events()
        .into_iter()
        .filter_map(|event| match event {
            Event::TestDiscoveryUpdated(snapshot) => Some(snapshot),
            _ => None,
        })
        .collect();
    assert!(discovery_events.iter().any(|snapshot| {
        snapshot.state == TestDiscoveryState::Discovering && snapshot.executed_count == 0
    }));

    // Repeating discovery must not duplicate entries and keeps identical ids.
    let previous_ids: Vec<String> = ready.tests.iter().map(|t| t.id.clone()).collect();
    let repeat_start = tools.test_start_discovery(discovery_request(&project, None));
    assert!(repeat_start.started);
    let repeated = wait_discovery(&tools, Duration::from_secs(5), |snapshot| {
        snapshot.state == TestDiscoveryState::Ready
            && snapshot.discovery_id != ready.discovery_id
    });
    assert_eq!(repeated.tests.len(), 8);
    let repeated_ids: Vec<String> = repeated.tests.iter().map(|t| t.id.clone()).collect();
    assert_eq!(repeated_ids, previous_ids);
}

#[test]
fn detects_xunit_nunit_and_mstest_runner_identity_offline() {
    let body = r#"
if [ "$1" = "test" ]; then
  project=$2
  shift 2
  list=0
  while [ $# -gt 0 ]; do
    case "$1" in
      --list-tests) list=1; shift;;
      --framework|--configuration|--filter|--results-directory|--logger) shift 2;;
      *) shift;;
    esac
  done
  if [ "$list" = "1" ]; then
    echo "The following Tests are available:"
    echo "    Sample.${project##*/}.Case"
    exit 0
  fi
fi
exit 0
"#;
    let harness = Harness::new("runners", "8.0.100 [/sdk]", "8.0.100", body);
    let xunit = harness.project(
        "XUnitProj/XUnitProj.csproj",
        r#"<Project Sdk="Microsoft.NET.Sdk"><PropertyGroup><TargetFramework>net8.0</TargetFramework></PropertyGroup><ItemGroup><PackageReference Include="xunit" Version="2.9.0" /></ItemGroup></Project>"#,
    );
    let nunit = harness.project(
        "NUnitProj/NUnitProj.csproj",
        r#"<Project Sdk="Microsoft.NET.Sdk"><PropertyGroup><TargetFramework>net8.0</TargetFramework></PropertyGroup><ItemGroup><PackageReference Include="NUnit" Version="4.0.0" /></ItemGroup></Project>"#,
    );
    let mstest = harness.project(
        "MSTestProj/MSTestProj.csproj",
        r#"<Project Sdk="Microsoft.NET.Sdk"><PropertyGroup><TargetFramework>net8.0</TargetFramework></PropertyGroup><ItemGroup><PackageReference Include="MSTest.TestFramework" Version="3.0.0" /></ItemGroup></Project>"#,
    );
    let tools = harness.tools();
    assert!(tools.grant());
    let request = TestDiscoveryRequest {
        targets: vec![
            TestDiscoveryTarget {
                target_id: "xunit".into(),
                project_path: xunit.to_string_lossy().into_owned(),
                project_name: "XUnitProj".into(),
                framework: None,
            },
            TestDiscoveryTarget {
                target_id: "nunit".into(),
                project_path: nunit.to_string_lossy().into_owned(),
                project_name: "NUnitProj".into(),
                framework: None,
            },
            TestDiscoveryTarget {
                target_id: "mstest".into(),
                project_path: mstest.to_string_lossy().into_owned(),
                project_name: "MSTestProj".into(),
                framework: None,
            },
        ],
        configuration: DotnetConfiguration::Debug,
        is_automatic: false,
    };
    assert!(tools.test_start_discovery(request).started);
    let snapshot = wait_discovery(&tools, Duration::from_secs(5), |snapshot| {
        snapshot.state == TestDiscoveryState::Ready
    });
    assert_eq!(snapshot.tests.len(), 3);
    let runner_for = |project: &Path| {
        snapshot
            .tests
            .iter()
            .find(|test| test.project_path == canonical_string(project))
            .map(|test| test.runner)
            .unwrap()
    };
    assert_eq!(runner_for(&xunit), TestRunnerKind::XUnit);
    assert_eq!(runner_for(&nunit), TestRunnerKind::NUnit);
    assert_eq!(runner_for(&mstest), TestRunnerKind::MsTest);
}

#[test]
fn reports_no_tests_when_discovery_succeeds_with_zero_tests() {
    let body = r#"
if [ "$1" = "test" ]; then
  echo "The following Tests are available:"
  exit 0
fi
exit 0
"#;
    let harness = Harness::new("notests", "8.0.100 [/sdk]", "8.0.100", body);
    let project = harness.project("Empty.Tests/Empty.Tests.csproj", &xunit_project_xml("net8.0"));
    let tools = harness.tools();
    assert!(tools.grant());
    assert!(tools.test_start_discovery(discovery_request(&project, None)).started);
    let snapshot = wait_discovery(&tools, Duration::from_secs(5), |snapshot| {
        snapshot.state == TestDiscoveryState::NoTests
    });
    assert!(snapshot.tests.is_empty());
    assert_eq!(snapshot.target_statuses[0].state, TestTargetRefreshState::NoTests);
    assert_eq!(snapshot.target_statuses[0].test_count, 0);
    assert!(!snapshot.is_stale);
}

#[test]
fn reports_missing_runtime_when_installed_sdk_cannot_satisfy_project_tfm() {
    let harness = Harness::new("runtime", "8.0.10 [/sdk]", "8.0.10", LIST_BODY);
    let project = harness.project("Future.Tests/Future.Tests.csproj", &xunit_project_xml("net9.0"));
    let tools = harness.tools();
    assert!(tools.grant());
    let start = tools.test_start_discovery(discovery_request(&project, None));
    assert!(start.started);
    let snapshot = wait_discovery(&tools, Duration::from_secs(5), |snapshot| {
        snapshot.state == TestDiscoveryState::MissingRuntime
    });
    assert!(snapshot.tests.is_empty());
    assert_eq!(snapshot.required_runtime.as_deref(), Some(".NET SDK 9.0"));
    assert_eq!(snapshot.detected_runtime.as_deref(), Some(".NET SDK 8.0.10"));
    assert!(snapshot.error_message.as_deref().unwrap_or("").contains("9.0"));
    assert_eq!(
        snapshot.target_statuses[0].state,
        TestTargetRefreshState::MissingRuntime
    );
    let log = harness.log_text();
    assert!(log.contains("--list-sdks"));
    assert!(!log.contains("--list-tests"));
}

#[test]
fn reconciles_only_completed_targets_and_preserves_stale_results_on_failure() {
    let body = r#"
if [ "$1" = "test" ]; then
  project=$2
  shift 2
  list=0
  while [ $# -gt 0 ]; do
    case "$1" in
      --list-tests) list=1; shift;;
      --framework|--configuration|--filter|--results-directory|--logger) shift 2;;
      *) shift;;
    esac
  done
  if [ "$list" = "1" ]; then
    mode=$(cat "$MODE_FILE" 2>/dev/null || echo ok)
    case "${project##*/}" in
      A.Tests.csproj)
        echo "The following Tests are available:"
        if [ "$mode" = "changed" ]; then
          echo "    A.Tests.NewCase"
        else
          echo "    A.Tests.Original"
        fi
        exit 0
        ;;
      B.Tests.csproj)
        if [ "$mode" = "changed" ]; then
          echo "error: restore failed for B" >&2
          exit 1
        fi
        echo "The following Tests are available:"
        echo "    B.Tests.Kept"
        exit 0
        ;;
    esac
  fi
fi
exit 0
"#;
    let harness = Harness::new("partial", "8.0.100 [/sdk]", "8.0.100", body);
    let mode_file = harness.path().join("mode");
    write(&mode_file, "ok");
    // Inject MODE_FILE into the fake dotnet script body via wrapper environment.
    let script_path = harness.script_dir.join("dotnet");
    let original = fs::read_to_string(&script_path).unwrap();
    let patched = original.replace(
        "export MODE_FILE",
        &format!("export MODE_FILE=\"{}\"", mode_file.display()),
    );
    let patched = format!(
        "#!/bin/sh\nMODE_FILE=\"{}\"\nexport MODE_FILE\n{}",
        mode_file.display(),
        patched.trim_start_matches("#!/bin/sh\n")
    );
    fs::write(&script_path, patched).expect("patch script");
    fs::set_permissions(&script_path, fs::Permissions::from_mode(0o755)).unwrap();

    let project_a = harness.project(
        "A.Tests/A.Tests.csproj",
        r#"<Project Sdk="Microsoft.NET.Sdk"><PropertyGroup><TargetFramework>net8.0</TargetFramework></PropertyGroup><ItemGroup><PackageReference Include="xunit" Version="2.9.0" /></ItemGroup></Project>"#,
    );
    let project_b = harness.project(
        "B.Tests/B.Tests.csproj",
        r#"<Project Sdk="Microsoft.NET.Sdk"><PropertyGroup><TargetFramework>net8.0</TargetFramework></PropertyGroup><ItemGroup><PackageReference Include="NUnit" Version="4.0.0" /></ItemGroup></Project>"#,
    );
    let tools = harness.tools();
    assert!(tools.grant());
    let request = || TestDiscoveryRequest {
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
    assert!(tools.test_start_discovery(request()).started);
    let first = wait_discovery(&tools, Duration::from_secs(5), |snapshot| {
        snapshot.state == TestDiscoveryState::Ready
    });
    let displays: Vec<&str> = first.tests.iter().map(|t| t.display_name.as_str()).collect();
    assert!(displays.contains(&"A.Tests.Original"));
    assert!(displays.contains(&"B.Tests.Kept"));
    let first_timestamp = first.last_succeeded_timestamp_ms.expect("first timestamp");

    write(&mode_file, "changed");
    assert!(tools.test_start_discovery(request()).started);
    let failed = wait_discovery(&tools, Duration::from_secs(5), |snapshot| {
        snapshot.state == TestDiscoveryState::FailedStale
    });
    let displays: Vec<&str> = failed.tests.iter().map(|t| t.display_name.as_str()).collect();
    assert!(displays.contains(&"A.Tests.NewCase"));
    assert!(!displays.contains(&"A.Tests.Original"));
    assert!(displays.contains(&"B.Tests.Kept"));
    assert!(failed.is_stale);
    assert!(failed.last_succeeded_timestamp_ms.unwrap() >= first_timestamp);
    assert!(failed.error_message.as_deref().unwrap_or("").contains("B"));
    let status_a = failed
        .target_statuses
        .iter()
        .find(|status| status.project_path == canonical_string(&project_a))
        .unwrap();
    let status_b = failed
        .target_statuses
        .iter()
        .find(|status| status.project_path == canonical_string(&project_b))
        .unwrap();
    assert_eq!(status_a.state, TestTargetRefreshState::Refreshed);
    assert_eq!(status_a.test_count, 1);
    assert_eq!(status_b.state, TestTargetRefreshState::NotRefreshed);
    assert_eq!(status_b.test_count, 1);
    assert!(status_b.error_message.is_some());
}

#[test]
fn untrusted_workspace_never_spawns_and_automatic_discovery_deduplicates() {
    let body = r#"
if [ "$1" = "test" ]; then
  list=0
  shift
  while [ $# -gt 0 ]; do
    case "$1" in
      --list-tests) list=1; shift;;
      --framework|--configuration|--filter|--results-directory|--logger) shift 2;;
      *) shift;;
    esac
  done
  if [ "$list" = "1" ]; then
    printf 'LIST\n' >> "$LOG"
    sleep 0.15
    echo "The following Tests are available:"
    echo "    Harbor.Tests.CheckoutTests.Pay"
    exit 0
  fi
  printf 'RUN\n' >> "$LOG"
fi
exit 0
"#;
    let harness = Harness::new("automatic", "8.0.100 [/sdk]", "8.0.100", body);
    let project = harness.project("Harbor.Tests/Harbor.Tests.csproj", &xunit_project_xml("net8.0"));
    let tools = harness.tools();
    let manual = tools.test_start_discovery(discovery_request(&project, None));
    assert!(!manual.started);
    assert_eq!(manual.discovery_id, 0);
    assert!(
        manual
            .rejection_reason
            .as_deref()
            .unwrap_or("")
            .to_lowercase()
            .contains("trust")
    );
    let mut automatic_request = discovery_request(&project, None);
    automatic_request.is_automatic = true;
    let auto_denied = tools.test_start_discovery(automatic_request.clone());
    assert!(!auto_denied.started);
    assert!(auto_denied.rejection_reason.is_none());
    assert_eq!(harness.log_text().trim(), "");
    assert_eq!(
        tools.test_get_discovery_snapshot().state,
        TestDiscoveryState::Idle
    );

    assert!(tools.grant());
    let first = tools.test_start_discovery(automatic_request.clone());
    assert!(first.started);
    let second = tools.test_start_discovery(automatic_request.clone());
    assert!(!second.started);
    let ready = wait_discovery(&tools, Duration::from_secs(5), |snapshot| {
        snapshot.state == TestDiscoveryState::Ready
    });
    assert_eq!(ready.tests.len(), 1);
    let after = tools.test_start_discovery(automatic_request);
    assert!(!after.started);
    let log = harness.log_text();
    assert_eq!(log.matches("LIST").count(), 1);
    assert_eq!(log.matches("RUN").count(), 0);
    assert!(!log.contains("--filter"));
}

#[test]
fn cache_load_marks_unverified_restricted_and_never_spawns() {
    let body = r#"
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
    echo "The following Tests are available:"
    echo "    Harbor.Tests.CheckoutTests.Pay"
    echo "    Harbor.Tests.CheckoutTests.Refund"
    exit 0
  fi
  if [ -n "$filter" ]; then
    echo "  Passed Harbor.Tests.CheckoutTests.Pay [5 ms]"
    exit 0
  fi
fi
exit 0
"#;
    let harness = Harness::new("cache", "8.0.100 [/sdk]", "8.0.100", body);
    let project = harness.project("Harbor.Tests/Harbor.Tests.csproj", &xunit_project_xml("net8.0"));
    let tools = harness.tools();
    assert!(tools.grant());
    assert!(tools.test_start_discovery(discovery_request(&project, None)).started);
    let ready = wait_discovery(&tools, Duration::from_secs(5), |snapshot| {
        snapshot.state == TestDiscoveryState::Ready
    });
    let pay_id = ready
        .tests
        .iter()
        .find(|test| test.display_name.ends_with("CheckoutTests.Pay"))
        .unwrap()
        .id
        .clone();
    let start_run = tools.test_start_single_run(TestRunSingleRequest {
        test_id: pay_id.clone(),
        configuration: DotnetConfiguration::Debug,
        allow_broadened_parameterized_run: false,
    });
    assert!(start_run.started, "{start_run:?}");
    let run_id = start_run.run_id;
    let deadline = Instant::now() + Duration::from_secs(5);
    loop {
        let snapshot = tools.test_get_run_snapshot(run_id).expect("run snapshot");
        if snapshot.state == TestRunState::Completed {
            assert_eq!(snapshot.passed_count, 1);
            break;
        }
        assert!(Instant::now() < deadline, "timed out waiting for run");
        thread::sleep(Duration::from_millis(5));
    }
    let cache_file = harness.storage().join("test-explorer-cache.json");
    assert!(cache_file.is_file(), "cache file should be written");

    harness.clear_log();
    let trusted_tools = harness.tools();
    let cached = trusted_tools.test_load_cached();
    assert_eq!(cached.state, TestDiscoveryState::Ready);
    assert!(cached.is_unverified_cache);
    assert!(cached.cached_timestamp_ms.is_some());
    assert_eq!(cached.tests.len(), 2);
    assert_eq!(cached.cached_results.len(), 1);
    let cached_result = &cached.cached_results[0];
    assert_eq!(cached_result.test_id, pay_id);
    assert_eq!(cached_result.outcome, TestOutcomeKind::Passed);
    assert_eq!(harness.log_text().trim(), "");

    tools.revoke();
    let restricted_tools = harness.tools();
    assert!(!restricted_tools.is_trusted());
    let restricted = restricted_tools.test_load_cached();
    assert_eq!(restricted.state, TestDiscoveryState::RestrictedCached);
    assert!(restricted.is_unverified_cache);
    assert_eq!(restricted.tests.len(), 2);
    assert_eq!(restricted.cached_results.len(), 1);
    assert_eq!(harness.log_text().trim(), "");

    // Cache entries are scoped per canonical workspace.
    let other_project = harness.project(
        "Other.Tests/Other.Tests.csproj",
        &xunit_project_xml("net8.0"),
    );
    let other_root = harness.path().join("other_workspace");
    fs::create_dir_all(&other_root).unwrap();
    let other_tools = WorkspaceTools::new(
        other_root.to_string_lossy().into_owned(),
        harness.storage().to_string_lossy().into_owned(),
    );
    let empty = other_tools.test_load_cached();
    assert!(empty.tests.is_empty());
    assert!(empty.cached_results.is_empty());
    let _ = other_project;
}

#[test]
fn cancels_discovery_and_kills_its_process_group() {
    let body = r#"
if [ "$1" = "test" ]; then
  echo "$$" > "$PID_FILE"
  sleep 30 &
  wait
  exit 0
fi
exit 0
"#;
    let harness = Harness::new("cancel", "8.0.100 [/sdk]", "8.0.100", body);
    let pid_file = harness.path().join("pid");
    let script_path = harness.script_dir.join("dotnet");
    let original = fs::read_to_string(&script_path).unwrap();
    let patched = format!(
        "#!/bin/sh\nPID_FILE=\"{}\"\nexport PID_FILE\n{}",
        pid_file.display(),
        original.trim_start_matches("#!/bin/sh\n")
    );
    fs::write(&script_path, patched).unwrap();
    fs::set_permissions(&script_path, fs::Permissions::from_mode(0o755)).unwrap();
    let project = harness.project("Slow.Tests/Slow.Tests.csproj", &xunit_project_xml("net8.0"));
    let tools = harness.tools();
    assert!(tools.grant());
    let recorder = EventRecorder::new();
    let start = tools.test_start_discovery(discovery_request(&project, None));
    assert!(start.started);
    let deadline = Instant::now() + Duration::from_secs(5);
    while !pid_file.is_file() {
        assert!(Instant::now() < deadline, "fake dotnet did not start");
        thread::sleep(Duration::from_millis(5));
    }
    let pid: i32 = fs::read_to_string(&pid_file)
        .unwrap()
        .trim()
        .parse()
        .unwrap();
    let cancel_at = Instant::now();
    tools.test_cancel_discovery(start.discovery_id);
    let cancelled = wait_discovery(&tools, Duration::from_secs(2), |snapshot| {
        snapshot.state == TestDiscoveryState::Cancelled
    });
    assert!(cancel_at.elapsed() < Duration::from_secs(2));
    assert!(
        cancelled
            .error_message
            .as_deref()
            .unwrap_or("")
            .to_lowercase()
            .contains("cancel")
    );
    recorder.wait_for(Duration::from_secs(1), |events| {
        events.iter().any(|event| {
            matches!(
                event,
                Event::TestDiscoveryUpdated(snapshot)
                    if snapshot.state == TestDiscoveryState::Cancelled
            )
        })
    });
    let mut alive = true;
    for _ in 0..100 {
        unsafe {
            let rc = libc::kill(pid, 0);
            if rc != 0 {
                alive = false;
                break;
            }
        }
        thread::sleep(Duration::from_millis(5));
    }
    assert!(!alive, "discovery process should be terminated");
}

#[test]
fn uses_fast_no_build_discovery_when_assembly_exists_and_falls_back_once_on_failure() {
    let body = r#"
if [ "$1" = "test" ]; then
  list=0
  no_build=0
  shift
  while [ $# -gt 0 ]; do
    case "$1" in
      --list-tests) list=1; shift;;
      --no-build) no_build=1; shift;;
      --framework|--configuration) shift 2;;
      *) shift;;
    esac
  done
  if [ "$list" = "1" ]; then
    if [ "$no_build" = "1" ]; then
      echo "FAST" >> "$LOG"
      if [ -f "${LOG}.fail" ]; then
        echo "Build failed: test assembly is outdated." >&2
        exit 1
      fi
      echo "The following Tests are available:"
      echo "    Harbor.Tests.CheckoutTests.FastCase"
      exit 0
    fi
    echo "SLOW" >> "$LOG"
    echo "The following Tests are available:"
    echo "    Harbor.Tests.CheckoutTests.SlowCase"
    exit 0
  fi
fi
exit 0
"#;
    let harness = Harness::new("nobuild", "8.0.100 [/sdk]", "8.0.100", body);
    let project = harness.project(
        "Harbor.Tests/Harbor.Tests.csproj",
        &xunit_project_xml("net8.0"),
    );
    // Without a compiled assembly, discovery must not pass --no-build.
    let tools = harness.tools();
    assert!(tools.grant());
    assert!(tools.test_start_discovery(discovery_request(&project, None)).started);
    let baseline = wait_discovery(&tools, Duration::from_secs(5), |snapshot| {
        snapshot.state == TestDiscoveryState::Ready
    });
    assert!(baseline.tests.iter().any(|t| t.display_name.ends_with("SlowCase")));
    assert!(!harness.log_text().contains("--no-build"));

    // With a compiled test assembly on disk, discovery tries --no-build first.
    let assembly = harness
        .workspace
        .join("Harbor.Tests/bin/Debug/net8.0/Harbor.Tests.dll");
    write(&assembly, "compiled assembly");
    harness.clear_log();
    assert!(tools.test_start_discovery(discovery_request(&project, None)).started);
    let fast = wait_discovery(&tools, Duration::from_secs(5), |snapshot| {
        snapshot.state == TestDiscoveryState::Ready
            && snapshot.tests.iter().any(|t| t.display_name.ends_with("FastCase"))
    });
    assert_eq!(fast.tests.len(), 1);
    let fast_log = harness.log_text();
    assert!(fast_log.contains("--no-build"));
    assert_eq!(fast_log.matches("FAST").count(), 1);
    assert_eq!(fast_log.matches("SLOW").count(), 0);

    // If --no-build fails, discovery automatically falls back once to a full run.
    let fail_marker = PathBuf::from(format!("{}.fail", harness.log.display()));
    write(&fail_marker, "stale");
    harness.clear_log();
    assert!(tools.test_start_discovery(discovery_request(&project, None)).started);
    let fallback = wait_discovery(&tools, Duration::from_secs(5), |snapshot| {
        snapshot.state == TestDiscoveryState::Ready
            && snapshot.tests.iter().any(|t| t.display_name.ends_with("SlowCase"))
    });
    assert_eq!(fallback.tests.len(), 1);
    let fallback_log = harness.log_text();
    assert_eq!(fallback_log.matches("FAST").count(), 1);
    assert_eq!(fallback_log.matches("SLOW").count(), 1);
    assert_eq!(fallback_log.matches("--no-build").count(), 1);
}
