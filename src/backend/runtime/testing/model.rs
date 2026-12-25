//! Public UniFFI models for Test Explorer discovery, execution, live outcomes,
//! rerun selection, and declaration resolution (#107–#114).

use crate::dotnet::targets::DotnetConfiguration;

/// Test framework identity detected offline from project package references.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, uniffi::Enum)]
pub enum TestRunnerKind {
    XUnit,
    NUnit,
    MsTest,
    Unknown,
}

impl TestRunnerKind {
    pub fn as_str(&self) -> &'static str {
        match self {
            TestRunnerKind::XUnit => "xunit",
            TestRunnerKind::NUnit => "nunit",
            TestRunnerKind::MsTest => "mstest",
            TestRunnerKind::Unknown => "unknown",
        }
    }

    pub fn display_name(&self) -> &'static str {
        match self {
            TestRunnerKind::XUnit => "xUnit",
            TestRunnerKind::NUnit => "NUnit",
            TestRunnerKind::MsTest => "MSTest",
            TestRunnerKind::Unknown => "Unknown test runner",
        }
    }
}

/// One test case identity captured together with its project, framework, and
/// runner so multi-targeted projects keep distinct entries.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct TestCaseIdentity {
    pub id: String,
    pub project_path: String,
    pub project_name: String,
    pub framework: String,
    pub runner: TestRunnerKind,
    pub fully_qualified_name: String,
    pub display_name: String,
    pub is_parameterized: bool,
    pub method_name: String,
    pub class_name: String,
    pub parameter_group_key: String,
    pub source_file: Option<String>,
    pub source_line: Option<u32>,
}

/// Lifecycle state of Test Explorer discovery.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Enum)]
pub enum TestDiscoveryState {
    Idle,
    Discovering,
    Ready,
    NoTests,
    MissingRuntime,
    FailedStale,
    RestrictedCached,
    Cancelled,
}

/// Refresh status of one discovery target.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Enum)]
pub enum TestTargetRefreshState {
    Pending,
    Refreshed,
    NoTests,
    NotRefreshed,
    MissingRuntime,
    Failed,
}

/// Per-target discovery status shown alongside stale or partial results.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct TestTargetStatus {
    pub project_path: String,
    pub project_name: String,
    pub framework: String,
    pub state: TestTargetRefreshState,
    pub test_count: u32,
    pub error_message: Option<String>,
}

/// One project/framework target requested for discovery.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct TestDiscoveryTarget {
    pub target_id: String,
    pub project_path: String,
    pub project_name: String,
    pub framework: Option<String>,
}

/// Request to discover tests for a selected target set.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct TestDiscoveryRequest {
    pub targets: Vec<TestDiscoveryTarget>,
    pub configuration: DotnetConfiguration,
    pub is_automatic: bool,
}

/// Immutable snapshot of the Test Explorer discovery state.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct TestDiscoverySnapshot {
    pub workspace_path: String,
    pub discovery_id: u64,
    pub state: TestDiscoveryState,
    pub is_stale: bool,
    pub is_unverified_cache: bool,
    pub is_automatic: bool,
    pub completed_targets: u32,
    pub total_targets: u32,
    pub executed_count: u32,
    pub current_project: Option<String>,
    pub tests: Vec<TestCaseIdentity>,
    pub last_succeeded_timestamp_ms: Option<u64>,
    pub cached_timestamp_ms: Option<u64>,
    pub error_message: Option<String>,
    pub required_runtime: Option<String>,
    pub detected_runtime: Option<String>,
    pub target_statuses: Vec<TestTargetStatus>,
    pub cached_results: Vec<TestCaseResult>,
}

/// Result of requesting a discovery start.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct TestDiscoveryStartResult {
    pub started: bool,
    pub discovery_id: u64,
    pub snapshot: Option<TestDiscoverySnapshot>,
    pub rejection_reason: Option<String>,
}

/// Per-test execution state.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Enum)]
pub enum TestOutcomeKind {
    NotRun,
    Queued,
    Running,
    Passed,
    Failed,
    Skipped,
}

/// Lifecycle state of one test run.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Enum)]
pub enum TestRunState {
    Queued,
    Running,
    Completed,
    Failed,
    Cancelled,
}

/// Group selection kind for a test run.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Enum)]
pub enum TestRunGroupKind {
    ClassGroup,
    ProjectGroup,
    AllTargets,
    ExplicitList,
    MethodGroup,
}

/// One parsed stack frame from a test failure.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct TestStackFrame {
    pub file_path: Option<String>,
    pub file_name: Option<String>,
    pub line: Option<u32>,
    pub symbol: String,
}

/// Live/final outcome and failure details for one test case in a run.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct TestCaseResult {
    pub workspace_path: String,
    pub run_id: u64,
    pub test_id: String,
    pub project_path: String,
    pub project_name: String,
    pub framework: String,
    pub runner: TestRunnerKind,
    pub fully_qualified_name: String,
    pub display_name: String,
    pub class_name: String,
    pub method_name: String,
    pub outcome: TestOutcomeKind,
    pub duration_ms: Option<u64>,
    pub error_message: Option<String>,
    pub expected: Option<String>,
    pub actual: Option<String>,
    pub stdout: Option<String>,
    pub stderr: Option<String>,
    pub skip_reason: Option<String>,
    pub stack_frames: Vec<TestStackFrame>,
    pub timestamp_ms: u64,
}

/// Immutable snapshot of one test run and its per-case states/counts.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct TestRunSnapshot {
    pub workspace_path: String,
    pub run_id: u64,
    pub state: TestRunState,
    pub group_kind: TestRunGroupKind,
    pub scope_label: String,
    pub results: Vec<TestCaseResult>,
    pub passed_count: u32,
    pub failed_count: u32,
    pub skipped_count: u32,
    pub running_count: u32,
    pub queued_count: u32,
    pub not_run_count: u32,
    pub started_at_ms: u64,
    pub finished_at_ms: Option<u64>,
    pub duration_ms: u64,
    pub message: Option<String>,
}

/// Ambiguity guard payload when a single parameterized row cannot be isolated.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct TestRunAmbiguity {
    pub selected_test_id: String,
    pub selected_display_name: String,
    pub method_name: String,
    pub runner: TestRunnerKind,
    pub matching_test_ids: Vec<String>,
    pub matching_display_names: Vec<String>,
    pub explanation: String,
}

/// Result of requesting a single, group, or rerun-failed test run.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct TestRunStartResult {
    pub started: bool,
    pub run_id: u64,
    pub snapshot: Option<TestRunSnapshot>,
    pub rejection_reason: Option<String>,
    pub ambiguity: Option<TestRunAmbiguity>,
    pub unavailable_test_ids: Vec<String>,
    pub unavailable_display_names: Vec<String>,
}

/// Request to run exactly one selected test.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct TestRunSingleRequest {
    pub test_id: String,
    pub configuration: DotnetConfiguration,
    pub allow_broadened_parameterized_run: bool,
}

/// Request to run a class, project, method, explicit, or all-targets group.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct TestRunGroupRequest {
    pub kind: TestRunGroupKind,
    pub project_path: Option<String>,
    pub framework: Option<String>,
    pub class_name: Option<String>,
    pub method_name: Option<String>,
    pub test_ids: Vec<String>,
    pub configuration: DotnetConfiguration,
}

/// Request to rerun only tests whose latest completed outcome failed.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct TestRerunFailedRequest {
    pub project_path: Option<String>,
    pub framework: Option<String>,
    pub class_name: Option<String>,
    pub visible_test_ids: Vec<String>,
    pub configuration: DotnetConfiguration,
}

/// State of declaration resolution.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Enum)]
pub enum TestDeclarationResolutionState {
    Resolved,
    Ambiguous,
    Missing,
}

/// One source declaration candidate.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct TestDeclarationCandidate {
    pub file_path: String,
    pub display_location: String,
    pub line: u32,
    pub column: u32,
    pub signature: String,
    pub preview_lines: Vec<String>,
}

/// Result of resolving a test at its source declaration (#114).
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct TestDeclarationResolution {
    pub test_id: String,
    pub state: TestDeclarationResolutionState,
    pub candidates: Vec<TestDeclarationCandidate>,
    pub reason: Option<String>,
}

impl TestCaseIdentity {
    pub(crate) fn canonical_id(
        project_path: &str,
        framework: &str,
        runner: TestRunnerKind,
        fully_qualified_name: &str,
        display_name: &str,
    ) -> String {
        format!(
            "{project_path}|{framework}|{}|{fully_qualified_name}|{display_name}",
            runner.as_str()
        )
    }

    pub(crate) fn canonical_parameter_group(
        project_path: &str,
        framework: &str,
        class_name: &str,
        method_name: &str,
    ) -> String {
        format!("{project_path}|{framework}|{class_name}|{method_name}")
    }
}
