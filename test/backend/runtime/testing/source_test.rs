// Tests for testing::source declaration resolution (#114).
use std::env;
use std::ffi::OsString;
use std::fs;
use std::os::unix::fs::PermissionsExt;
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::{Mutex, MutexGuard};
use std::thread;
use std::time::{Duration, Instant};

use mink_runtime::dotnet::targets::DotnetConfiguration;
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
            "mink-test-source-{label}-{}-{id}",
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

fn line_of(contents: &str, needle: &str) -> u32 {
    contents
        .lines()
        .position(|line| line.contains(needle))
        .map(|index| index as u32 + 1)
        .expect("needle present")
}

fn project_xml() -> &'static str {
    r#"<Project Sdk="Microsoft.NET.Sdk">
  <PropertyGroup>
    <TargetFramework>net8.0</TargetFramework>
  </PropertyGroup>
  <ItemGroup>
    <PackageReference Include="xunit" Version="2.9.0" />
  </ItemGroup>
</Project>
"#
}

struct Harness {
    _root: TempRoot,
    workspace: PathBuf,
    storage: PathBuf,
    _path_guard: PathGuard,
}

impl Harness {
    fn new(label: &str) -> Self {
        let root = TempRoot::new(label);
        let workspace = root.path().join("workspace");
        let storage = root.path().join("storage");
        let script_dir = root.path().join("bin");
        fs::create_dir_all(&workspace).unwrap();
        fs::create_dir_all(&storage).unwrap();
        fs::create_dir_all(&script_dir).unwrap();
        let log = root.path().join("dotnet.log");
        write(&log, "");
        let script = format!(
            r#"#!/bin/sh
LOG="{log}"
printf '%s\n' "$*" >> "$LOG"
if [ "$1" = "--list-sdks" ]; then
  echo "8.0.100 [/sdk]"
  exit 0
fi
if [ "$1" = "--version" ]; then
  echo "8.0.100"
  exit 0
fi
if [ "$1" = "test" ]; then
  project=$2
  list=0
  shift 2
  while [ $# -gt 0 ]; do
    case "$1" in
      --list-tests) list=1; shift;;
      --framework|--configuration|--filter|--results-directory|--logger) shift 2;;
      *) shift;;
    esac
  done
  if [ "$list" = "1" ]; then
    echo "The following Tests are available:"
    case "${{project##*/}}" in
      Harbor.Api.Tests.csproj)
        echo "    Harbor.Api.Tests.CheckoutTests.Pay"
        echo "    Harbor.Api.Tests.CheckoutTests.Refund"
        echo "    Harbor.Api.Tests.OverloadTests.Calc"
        echo "    Harbor.Api.Tests.GhostTests.MissingMethod"
        ;;
      Harbor.Other.Tests.csproj)
        echo "    Harbor.Other.Tests.CheckoutTests.Pay"
        ;;
    esac
    exit 0
  fi
fi
exit 0
"#,
            log = log.display()
        );
        let script_path = script_dir.join("dotnet");
        fs::write(&script_path, script).unwrap();
        fs::set_permissions(&script_path, fs::Permissions::from_mode(0o755)).unwrap();
        let path_guard = PathGuard::prepend(&script_dir);
        Self {
            _root: root,
            workspace,
            storage,
            _path_guard: path_guard,
        }
    }

    fn project(&self, relative: &str, contents: &str) -> PathBuf {
        let path = self.workspace.join(relative);
        write(&path, contents);
        path
    }

    fn tools(&self) -> std::sync::Arc<WorkspaceTools> {
        WorkspaceTools::new(
            self.workspace.to_string_lossy().into_owned(),
            self.storage.to_string_lossy().into_owned(),
        )
    }
}

fn discover_all(tools: &WorkspaceTools, projects: &[&Path]) -> TestDiscoverySnapshot {
    let request = TestDiscoveryRequest {
        targets: projects
            .iter()
            .map(|project| TestDiscoveryTarget {
                target_id: canonical_string(project),
                project_path: project.to_string_lossy().into_owned(),
                project_name: project
                    .file_stem()
                    .unwrap_or_default()
                    .to_string_lossy()
                    .into_owned(),
                framework: None,
            })
            .collect(),
        configuration: DotnetConfiguration::Debug,
        is_automatic: false,
    };
    let start = tools.test_start_discovery(request);
    assert!(start.started, "{start:?}");
    let deadline = Instant::now() + Duration::from_secs(5);
    loop {
        let snapshot = tools.test_get_discovery_snapshot();
        if snapshot.state == TestDiscoveryState::Ready {
            return snapshot;
        }
        assert!(Instant::now() < deadline, "discovery timeout: {snapshot:?}");
        thread::sleep(Duration::from_millis(5));
    }
}

const API_SOURCE: &str = r#"using Xunit;

namespace Harbor.Api.Tests;

public class CheckoutTests
{
    [Fact]
    public void Pay()
    {
        Pay(1);
    }

    [Fact]
    public void Refund()
    {
    }
}
"#;

const OVERLOAD_SOURCE: &str = r#"namespace Harbor.Api.Tests;

public class OverloadTests
{
    public void Calc()
    {
    }

    public void Calc(int value)
    {
    }
}
"#;

const OTHER_CLASS_SOURCE: &str = r#"namespace Harbor.Api.Tests;

public class OtherTests
{
    public void Pay()
    {
    }
}
"#;

const SIBLING_SOURCE: &str = r#"namespace Harbor.Other.Tests;

public class CheckoutTests
{
    public void Pay()
    {
    }

    public void MissingMethod()
    {
    }
}
"#;

#[test]
fn resolves_declarations_scoped_to_selected_project_and_prefers_matching_class() {
    let harness = Harness::new("scope");
    let api_project = harness.project(
        "Harbor.Api.Tests/Harbor.Api.Tests.csproj",
        project_xml(),
    );
    let api_source_path = harness.project(
        "Harbor.Api.Tests/CheckoutTests.cs",
        API_SOURCE,
    );
    let _overload = harness.project(
        "Harbor.Api.Tests/OverloadTests.cs",
        OVERLOAD_SOURCE,
    );
    let _other_class = harness.project(
        "Harbor.Api.Tests/OtherTests.cs",
        OTHER_CLASS_SOURCE,
    );
    // Generated or copied files inside bin/obj must never be scanned.
    harness.project(
        "Harbor.Api.Tests/obj/Generated.cs",
        "namespace Harbor.Api.Tests; public class CheckoutTests { public void Pay() {} }",
    );
    harness.project(
        "Harbor.Api.Tests/bin/Debug/Copied.cs",
        "namespace Harbor.Api.Tests; public class CheckoutTests { public void Pay() {} }",
    );
    let other_project = harness.project(
        "Harbor.Other.Tests/Harbor.Other.Tests.csproj",
        project_xml(),
    );
    let sibling_source_path = harness.project(
        "Harbor.Other.Tests/CheckoutTests.cs",
        SIBLING_SOURCE,
    );

    let tools = harness.tools();
    assert!(tools.grant());
    let discovered = discover_all(&tools, &[&api_project, &other_project]);
    assert_eq!(discovered.tests.len(), 5);
    let find_id = |project: &Path, suffix: &str| {
        discovered
            .tests
            .iter()
            .find(|test| {
                test.project_path == canonical_string(project)
                    && test.display_name.ends_with(suffix)
            })
            .unwrap()
            .id
            .clone()
    };

    let api_pay_id = find_id(&api_project, "CheckoutTests.Pay");
    let resolved = tools.test_resolve_declaration(api_pay_id.clone());
    assert_eq!(
        resolved.state,
        TestDeclarationResolutionState::Resolved,
        "{resolved:?}"
    );
    assert_eq!(resolved.test_id, api_pay_id);
    assert_eq!(resolved.candidates.len(), 1);
    let candidate = &resolved.candidates[0];
    assert_eq!(candidate.file_path, canonical_string(&api_source_path));
    let pay_line = line_of(API_SOURCE, "public void Pay()");
    assert_eq!(candidate.line, pay_line);
    assert_eq!(
        candidate.column as usize,
        API_SOURCE
            .lines()
            .find(|line| line.contains("public void Pay()"))
            .unwrap()
            .find("Pay")
            .unwrap()
            + 1
    );
    assert_eq!(candidate.signature, "public void Pay()");
    assert_eq!(
        candidate.display_location,
        format!("Harbor.Api.Tests / CheckoutTests.cs · {pay_line}")
    );
    assert_eq!(candidate.preview_lines.len(), 2);
    assert!(candidate.preview_lines[0].contains("public void Pay()"));
    assert!(candidate.preview_lines[1].contains("{"));

    let refund_id = find_id(&api_project, "CheckoutTests.Refund");
    let refund = tools.test_resolve_declaration(refund_id);
    assert_eq!(refund.state, TestDeclarationResolutionState::Resolved);
    assert_eq!(refund.candidates[0].line, line_of(API_SOURCE, "public void Refund()"));

    // Sibling project with the same class/test name resolves only to its own file.
    let sibling_pay_id = find_id(&other_project, "CheckoutTests.Pay");
    let sibling_resolved = tools.test_resolve_declaration(sibling_pay_id);
    assert_eq!(sibling_resolved.state, TestDeclarationResolutionState::Resolved);
    assert_eq!(
        sibling_resolved.candidates[0].file_path,
        canonical_string(&sibling_source_path)
    );
    assert_ne!(
        sibling_resolved.candidates[0].file_path,
        canonical_string(&api_source_path)
    );
}

#[test]
fn returns_ambiguous_candidates_for_overloads_and_missing_with_reason() {
    let harness = Harness::new("ambiguous");
    let api_project = harness.project(
        "Harbor.Api.Tests/Harbor.Api.Tests.csproj",
        project_xml(),
    );
    let api_source = harness.project("Harbor.Api.Tests/CheckoutTests.cs", API_SOURCE);
    let _overload = harness.project(
        "Harbor.Api.Tests/OverloadTests.cs",
        OVERLOAD_SOURCE,
    );
    let _other = harness.project(
        "Harbor.Api.Tests/OtherTests.cs",
        OTHER_CLASS_SOURCE,
    );
    let other_project = harness.project(
        "Harbor.Other.Tests/Harbor.Other.Tests.csproj",
        project_xml(),
    );
    let _sibling = harness.project(
        "Harbor.Other.Tests/CheckoutTests.cs",
        SIBLING_SOURCE,
    );
    let tools = harness.tools();
    assert!(tools.grant());
    let discovered = discover_all(&tools, &[&api_project, &other_project]);
    let id_for = |project: &Path, suffix: &str| {
        discovered
            .tests
            .iter()
            .find(|test| {
                test.project_path == canonical_string(project)
                    && test.display_name.ends_with(suffix)
            })
            .unwrap()
            .id
            .clone()
    };

    let overload_id = id_for(&api_project, "OverloadTests.Calc");
    let ambiguous = tools.test_resolve_declaration(overload_id);
    assert_eq!(
        ambiguous.state,
        TestDeclarationResolutionState::Ambiguous,
        "{ambiguous:?}"
    );
    assert_eq!(ambiguous.candidates.len(), 2);
    assert!(ambiguous.reason.as_deref().unwrap_or("").contains("2"));
    let lines: Vec<u32> = ambiguous.candidates.iter().map(|c| c.line).collect();
    assert!(lines.contains(&line_of(OVERLOAD_SOURCE, "public void Calc()")));
    assert!(lines.contains(&line_of(OVERLOAD_SOURCE, "public void Calc(int value)")));
    for candidate in &ambiguous.candidates {
        assert_eq!(candidate.preview_lines.len(), 2);
        assert!(candidate.display_location.starts_with("Harbor.Api.Tests / OverloadTests.cs · "));
        assert!(candidate.signature.contains("Calc("));
    }

    // Declaration exists only in the sibling project: never leak it into API's result.
    let missing_id = id_for(&api_project, "GhostTests.MissingMethod");
    let missing = tools.test_resolve_declaration(missing_id.clone());
    assert_eq!(
        missing.state,
        TestDeclarationResolutionState::Missing,
        "{missing:?}"
    );
    assert!(missing.candidates.is_empty());
    assert!(
        missing
            .reason
            .as_deref()
            .unwrap_or("")
            .contains("MissingMethod")
    );
    assert_eq!(missing.test_id, missing_id);

    let unknown = tools.test_resolve_declaration("not-a-discovered-test".to_string());
    assert_eq!(unknown.state, TestDeclarationResolutionState::Missing);
    assert!(
        unknown
            .reason
            .as_deref()
            .unwrap_or("")
            .to_lowercase()
            .contains("discovered")
    );
    let _ = api_source;
}

#[test]
fn prefers_verified_runner_supplied_location_and_rejects_outside_project() {
    let harness = Harness::new("runner-location");
    let project = harness.project("Runner.Tests/Runner.Tests.csproj", project_xml());
    let source = r#"namespace Runner.Tests;

public class RunnerTests
{
    [Fact]
    public void IdentityMethod()
    {
    }

    [Fact]
    public void OutsideProjectMethod()
    {
    }
}
"#;
    let project_source_path = harness.project("Runner.Tests/RunnerTests.cs", source);
    let sibling_source = r#"namespace Sibling.Tests;

public class SiblingTests
{
    public void OutsideProjectMethod()
    {
    }
}
"#;
    let sibling_source_path = harness.project("Sibling.Tests/SiblingTests.cs", sibling_source);
    let workspace_key = canonical_string(&harness.workspace);
    let project_path_string = canonical_string(&project);
    let project_dir = project.parent().unwrap();
    let runner_line = line_of(source, "[Fact]");
    let outside_line = line_of(sibling_source, "public void OutsideProjectMethod()");
    let identity_id = "cached-runner-identity";
    let outside_id = "cached-outside-identity";
    let cache = serde_json::json!({
        workspace_key.clone(): {
            "timestamp_ms": 1234u64,
            "last_succeeded_timestamp_ms": 1234u64,
            "tests": [
                {
                    "id": identity_id,
                    "project_path": project_path_string,
                    "project_name": "Runner.Tests",
                    "framework": "net8.0",
                    "runner": "xunit",
                    "fully_qualified_name": "Runner.Tests.RunnerTests.IdentityMethod",
                    "display_name": "Runner.Tests.RunnerTests.IdentityMethod",
                    "is_parameterized": false,
                    "method_name": "IdentityMethod",
                    "class_name": "Runner.Tests.RunnerTests",
                    "parameter_group_key": format!("{project_path_string}|net8.0|Runner.Tests.RunnerTests|IdentityMethod"),
                    "source_file": canonical_string(&project_source_path),
                    "source_line": runner_line,
                },
                {
                    "id": outside_id,
                    "project_path": canonical_string(&project),
                    "project_name": "Runner.Tests",
                    "framework": "net8.0",
                    "runner": "xunit",
                    "fully_qualified_name": "Runner.Tests.RunnerTests.OutsideProjectMethod",
                    "display_name": "Runner.Tests.RunnerTests.OutsideProjectMethod",
                    "is_parameterized": false,
                    "method_name": "OutsideProjectMethod",
                    "class_name": "Runner.Tests.RunnerTests",
                    "parameter_group_key": format!("{project_path_string}|net8.0|Runner.Tests.RunnerTests|OutsideProjectMethod"),
                    "source_file": canonical_string(&sibling_source_path),
                    "source_line": outside_line,
                },
            ],
            "target_statuses": [],
            "results": [],
        }
    });
    write(
        &harness.storage.join("test-explorer-cache.json"),
        &serde_json::to_string_pretty(&cache).unwrap(),
    );
    let tools = harness.tools();
    let cached = tools.test_load_cached();
    assert!(cached.is_unverified_cache);
    assert_eq!(cached.tests.len(), 2);

    let preferred = tools.test_resolve_declaration(identity_id.to_string());
    assert_eq!(preferred.state, TestDeclarationResolutionState::Resolved);
    assert_eq!(preferred.candidates[0].line, runner_line);
    assert_eq!(
        preferred.candidates[0].file_path,
        canonical_string(&project_source_path)
    );

    // Runner-supplied path outside the project directory is rejected and the
    // project-scoped scan finds the real declaration inside the project.
    let fallback = tools.test_resolve_declaration(outside_id.to_string());
    assert_eq!(fallback.state, TestDeclarationResolutionState::Resolved);
    assert_eq!(
        fallback.candidates[0].file_path,
        canonical_string(&project_source_path)
    );
    assert_eq!(
        fallback.candidates[0].line,
        line_of(source, "public void OutsideProjectMethod()")
    );
    assert!(
        fallback.candidates[0]
            .file_path
            .starts_with(&canonical_string(&project_dir))
    );
    assert_ne!(
        fallback.candidates[0].file_path,
        canonical_string(&sibling_source_path)
    );
}
