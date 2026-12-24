//! Offline .NET target discovery, launch profiles, unsaved input resolution,
//! bounded transcripts, build problem parsing, and process execution.

use std::path::Path;

pub mod diagnostics;
pub mod profiles;
pub mod runner;
pub mod targets;
pub mod transcript;
pub mod unsaved;

use diagnostics::ParsedBuildDiagnostic;
use profiles::DotnetLaunchProfilesReport;
use targets::{
    DotnetConfiguration, DotnetTargetSelection, DotnetTargetSelectionResult,
    DotnetWorkspaceTargets,
};
use unsaved::{DirtyDocumentInput, UnsavedResolution};

#[uniffi::export]
pub fn dotnet_discover_targets(workspace_path: String) -> DotnetWorkspaceTargets {
    targets::discover_dotnet_targets(Path::new(&workspace_path))
}

#[uniffi::export]
pub fn dotnet_select_target(
    targets: DotnetWorkspaceTargets,
    current: Option<DotnetTargetSelection>,
    target_id: String,
    configuration: DotnetConfiguration,
    framework: Option<String>,
) -> DotnetTargetSelectionResult {
    targets::select_target_combination(
        &targets,
        current.as_ref(),
        &target_id,
        configuration,
        framework.as_deref(),
    )
}

#[uniffi::export]
pub fn dotnet_inspect_launch_profiles(
    project_path: String,
    workspace_root: Option<String>,
) -> DotnetLaunchProfilesReport {
    profiles::inspect_launch_profiles(
        Path::new(&project_path),
        workspace_root.as_deref().map(Path::new),
    )
}

#[uniffi::export]
pub fn dotnet_resolve_unsaved_inputs(
    workspace_root: String,
    dirty_documents: Vec<DirtyDocumentInput>,
) -> UnsavedResolution {
    unsaved::resolve_unsaved_inputs(&workspace_root, &dirty_documents)
}

#[uniffi::export]
pub fn dotnet_parse_build_diagnostic(
    line: String,
    workspace_root: String,
    default_project_path: Option<String>,
    default_framework: Option<String>,
) -> Option<ParsedBuildDiagnostic> {
    diagnostics::parse_build_diagnostic_line(
        &line,
        Path::new(&workspace_root),
        default_project_path.as_deref().map(Path::new),
        default_framework.as_deref(),
    )
}
