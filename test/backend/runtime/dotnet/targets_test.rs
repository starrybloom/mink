// Tests for dotnet::targets (#92).
use std::fs;
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicU64, Ordering};

use mink_runtime::dotnet::targets::{
    DotnetConfiguration, DotnetTargetKind, DotnetTargetSelection, DotnetTargetSelectionResult,
    discover_dotnet_targets, resolve_artifacts_root, select_target_combination,
};

static NEXT_ID: AtomicU64 = AtomicU64::new(0);

fn temp_dir(label: &str) -> PathBuf {
    let id = NEXT_ID.fetch_add(1, Ordering::Relaxed);
    let path = std::env::temp_dir().join(format!(
        "mink_targets_{label}_{}_{}",
        std::process::id(),
        id
    ));
    fs::create_dir_all(&path).expect("create temp dir");
    path
}

fn write(path: &Path, contents: impl AsRef<[u8]>) {
    if let Some(parent) = path.parent() {
        fs::create_dir_all(parent).expect("create parent");
    }
    fs::write(path, contents).expect("write file");
}

fn project_xml(body: &str) -> String {
    format!(
        r#"<Project Sdk="Microsoft.NET.Sdk">
  <PropertyGroup>
{body}
  </PropertyGroup>
</Project>"#
    )
}

#[test]
fn discovers_project_directly_with_frameworks_and_output_metadata() {
    let root = temp_dir("project");
    let project = root.join("Harbor.Api.csproj");
    write(
        &project,
        r#"<Project Sdk="Microsoft.NET.Sdk.Web">
  <PropertyGroup>
    <TargetFrameworks> net9.0; net8.0 ; net9.0 ; </TargetFrameworks>
    <AssemblyName>Harbor.Api.Host</AssemblyName>
    <OutputType>Exe</OutputType>
    <OutputPath>bin\custom\</OutputPath>
  </PropertyGroup>
</Project>"#,
    );

    let workspace = discover_dotnet_targets(&project);
    assert_eq!(
        workspace.workspace_path,
        fs::canonicalize(&root).unwrap().to_string_lossy()
    );
    assert_eq!(workspace.targets.len(), 1);
    let target = &workspace.targets[0];
    assert_eq!(target.id, fs::canonicalize(&project).unwrap().to_string_lossy());
    assert_eq!(target.path, target.id);
    assert_eq!(target.name, "Harbor.Api");
    assert_eq!(target.kind, DotnetTargetKind::Project);
    assert_eq!(target.frameworks, vec!["net9.0", "net8.0"]);
    assert!(target.is_runnable);
    assert_eq!(target.output_type.as_deref(), Some("Exe"));
    assert_eq!(target.sdk.as_deref(), Some("Microsoft.NET.Sdk.Web"));
    assert_eq!(target.assembly_name, "Harbor.Api.Host");
    assert_eq!(target.output_path.as_deref(), Some("bin/custom/"));
    assert!(target.append_target_framework_to_output_path);
    assert!(!target.is_test_project);
    assert!(target.member_project_paths.is_empty());
    assert_eq!(target.unavailable_reason, None);

    let selection = workspace.default_selection.expect("default selection");
    assert_eq!(selection.target_id, target.id);
    assert_eq!(selection.configuration, DotnetConfiguration::Debug);
    assert_eq!(selection.framework.as_deref(), Some("net9.0"));

    let _ = fs::remove_dir_all(&root);
}

#[test]
fn classifies_library_test_and_sdk_runnable_projects() {
    let root = temp_dir("classify");

    let library = root.join("Harbor.Core.csproj");
    write(
        &library,
        project_xml("    <TargetFramework>net9.0</TargetFramework>"),
    );

    let web_default = root.join("Harbor.Web.csproj");
    write(
        &web_default,
        r#"<Project Sdk="Microsoft.NET.Sdk.Web">
  <PropertyGroup><TargetFramework>net9.0</TargetFramework></PropertyGroup>
</Project>"#,
    );

    let worker = root.join("Harbor.Worker.csproj");
    write(
        &worker,
        r#"<Project Sdk="Microsoft.NET.Sdk.Worker/8.0.100">
  <PropertyGroup><TargetFramework>net8.0</TargetFramework></PropertyGroup>
</Project>"#,
    );

    let blazor = root.join("Harbor.Blazor.csproj");
    write(
        &blazor,
        r#"<Project Sdk="Microsoft.NET.Sdk;Microsoft.NET.Sdk.BlazorWebAssembly">
  <PropertyGroup><TargetFramework>net8.0</TargetFramework></PropertyGroup>
</Project>"#,
    );

    let test_project = root.join("Harbor.Tests.csproj");
    write(
        &test_project,
        project_xml(
            "    <TargetFramework>net9.0</TargetFramework>\n    <OutputType>Exe</OutputType>\n    <IsTestProject>TRUE</IsTestProject>",
        ),
    );

    let library_with_web_sdk = root.join("Harbor.WebLib.csproj");
    write(
        &library_with_web_sdk,
        r#"<Project Sdk="Microsoft.NET.Sdk.Web">
  <PropertyGroup>
    <TargetFramework>net9.0</TargetFramework>
    <OutputType>Library</OutputType>
  </PropertyGroup>
</Project>"#,
    );

    let winexe = root.join("Harbor.Desktop.csproj");
    write(
        &winexe,
        project_xml(
            "    <TargetFramework>net9.0</TargetFramework>\n    <OutputType>WinExe</OutputType>",
        ),
    );

    let workspace = discover_dotnet_targets(&root);
    // Ordering: runnable first sorted by name, then non-runnable sorted by name.
    let names: Vec<&str> = workspace.targets.iter().map(|t| t.name.as_str()).collect();
    assert_eq!(
        names,
        vec![
            "Harbor.Blazor",
            "Harbor.Desktop",
            "Harbor.Web",
            "Harbor.Worker",
            "Harbor.Core",
            "Harbor.Tests",
            "Harbor.WebLib",
        ]
    );

    let by_name = |name: &str| {
        workspace
            .targets
            .iter()
            .find(|t| t.name == name)
            .expect("target present")
    };

    let core = by_name("Harbor.Core");
    assert!(!core.is_runnable);
    assert_eq!(core.unavailable_reason.as_deref(), Some("Library · not runnable"));
    assert_eq!(core.output_type, None);

    assert!(by_name("Harbor.Web").is_runnable);
    assert!(by_name("Harbor.Worker").is_runnable);
    assert!(by_name("Harbor.Blazor").is_runnable);
    assert!(by_name("Harbor.Desktop").is_runnable);

    let tests = by_name("Harbor.Tests");
    assert!(!tests.is_runnable);
    assert!(tests.is_test_project);
    assert_eq!(
        tests.unavailable_reason.as_deref(),
        Some("Test project · run from Test Explorer")
    );

    let web_lib = by_name("Harbor.WebLib");
    assert!(!web_lib.is_runnable);
    assert_eq!(web_lib.output_type.as_deref(), Some("Library"));

    let _ = fs::remove_dir_all(&root);
}

#[test]
fn honors_conditional_fallbacks_unresolved_expressions_and_false_flags() {
    let root = temp_dir("conditional");
    let project = root.join("Harbor.Api.csproj");
    write(
        &project,
        r#"<Project Sdk="Microsoft.NET.Sdk">
  <PropertyGroup>
    <TargetFrameworks>$(TargetFrameworksFromEnv);net8.0;$(Other);net8.0</TargetFrameworks>
    <OutputType>Library</OutputType>
    <AssemblyName>Fallback.Name</AssemblyName>
    <AppendTargetFrameworkToOutputPath>false</AppendTargetFrameworkToOutputPath>
    <IsTestProject>false</IsTestProject>
  </PropertyGroup>
  <PropertyGroup Condition="'$(Configuration)' == 'Debug'">
    <TargetFramework>net7.0</TargetFramework>
    <OutputType>Exe</OutputType>
  </PropertyGroup>
</Project>"#,
    );

    let workspace = discover_dotnet_targets(&project);
    let target = &workspace.targets[0];
    // Unconditional declarations win over conditional ones; unresolved
    // MSBuild expressions are skipped and duplicate TFMs collapsed.
    assert!(!target.is_runnable);
    assert_eq!(target.output_type.as_deref(), Some("Library"));
    assert_eq!(target.frameworks, vec!["net8.0"]);
    assert_eq!(target.assembly_name, "Fallback.Name");
    assert!(!target.append_target_framework_to_output_path);
    assert!(!target.is_test_project);

    // When there are no unconditional TFM/OutputType declarations, fall back.
    let conditional = root.join("Harbor.Conditional.csproj");
    write(
        &conditional,
        r#"<Project Sdk="Microsoft.NET.Sdk">
  <PropertyGroup Condition="'$(Configuration)' == 'Debug'">
    <TargetFrameworks>net9.0;net8.0</TargetFrameworks>
    <OutputType>Exe</OutputType>
  </PropertyGroup>
</Project>"#,
    );
    let workspace = discover_dotnet_targets(&conditional);
    let target = &workspace.targets[0];
    assert_eq!(target.frameworks, vec!["net9.0", "net8.0"]);
    assert_eq!(target.output_type.as_deref(), Some("Exe"));
    assert!(target.is_runnable);
    assert_eq!(target.assembly_name, "Harbor.Conditional");

    // Unconditional TargetFramework wins over conditional declarations and
    // a purely unresolved framework declaration yields no frameworks.
    let preferred = root.join("Harbor.Preferred.csproj");
    write(
        &preferred,
        r#"<Project Sdk="Microsoft.NET.Sdk">
  <PropertyGroup><TargetFramework>net9.0</TargetFramework></PropertyGroup>
  <PropertyGroup Condition="'$(Configuration)' == 'Debug'">
    <TargetFramework>net8.0</TargetFramework>
  </PropertyGroup>
</Project>"#,
    );
    let workspace = discover_dotnet_targets(&preferred);
    assert_eq!(workspace.targets[0].frameworks, vec!["net9.0"]);

    let unresolved = root.join("Harbor.Unresolved.csproj");
    write(
        &unresolved,
        r#"<Project Sdk="Microsoft.NET.Sdk">
  <PropertyGroup><TargetFramework>$(SomeTfm)</TargetFramework></PropertyGroup>
</Project>"#,
    );
    let workspace = discover_dotnet_targets(&unresolved);
    assert!(workspace.targets[0].frameworks.is_empty());
    assert!(!workspace.targets[0].is_runnable);

    let _ = fs::remove_dir_all(&root);
}

#[test]
fn parses_classic_solution_and_member_projects() {
    let root = temp_dir("sln");
    let sln = root.join("Harbor.sln");
    let api = root.join("src/Harbor.Api/Harbor.Api.csproj");
    let core = root.join("src/Harbor.Core/Harbor.Core.csproj");

    write(
        &api,
        project_xml(
            "    <TargetFramework>net9.0</TargetFramework>\n    <OutputType>Exe</OutputType>",
        ),
    );
    write(
        &core,
        project_xml("    <TargetFramework>net8.0</TargetFramework>"),
    );
    write(
        &sln,
        r#"
Microsoft Visual Studio Solution File, Format Version 12.00
Project("{FAE04EC0-301F-11D3-BF4B-00C04F79EFBC}") = "Harbor.Api", "src\Harbor.Api\Harbor.Api.csproj", "{11111111-1111-1111-1111-111111111111}"
EndProject
Project("{2150E333-8FDC-42A3-9474-1A3956D46DE8}") = "src", "src", "{22222222-2222-2222-2222-222222222222}"
EndProject
Project("{FAE04EC0-301F-11D3-BF4B-00C04F79EFBC}") = "Harbor.Core", "src/Harbor.Core/Harbor.Core.csproj", "{33333333-3333-3333-3333-333333333333}"
EndProject
Project("{FAE04EC0-301F-11D3-BF4B-00C04F79EFBC}") = "Duplicate", "src\Harbor.Api\Harbor.Api.csproj", "{44444444-4444-4444-4444-444444444444}"
EndProject
"#,
    );

    let workspace = discover_dotnet_targets(&sln);
    assert_eq!(workspace.targets.len(), 3);
    let solution = &workspace.targets[0];
    assert_eq!(solution.name, "Harbor.sln");
    assert_eq!(solution.kind, DotnetTargetKind::Solution);
    assert!(!solution.is_runnable);
    assert!(solution.frameworks.is_empty());
    assert_eq!(solution.unavailable_reason.as_deref(), Some("Solution · Build all"));
    assert_eq!(solution.assembly_name, "Harbor");
    assert_eq!(
        solution.member_project_paths,
        vec![
            fs::canonicalize(&api).unwrap().to_string_lossy().to_string(),
            fs::canonicalize(&core).unwrap().to_string_lossy().to_string(),
        ]
    );

    let names: Vec<&str> = workspace.targets.iter().map(|t| t.name.as_str()).collect();
    assert_eq!(names, vec!["Harbor.sln", "Harbor.Api", "Harbor.Core"]);
    assert!(workspace.targets[1].is_runnable);
    assert!(!workspace.targets[2].is_runnable);

    // Default selection prefers the runnable project.
    let default = workspace.default_selection.expect("default");
    assert_eq!(default.target_id, workspace.targets[1].id);
    assert_eq!(default.framework.as_deref(), Some("net9.0"));

    let _ = fs::remove_dir_all(&root);
}

#[test]
fn parses_slnx_with_nested_folders() {
    let root = temp_dir("slnx");
    let slnx = root.join("Harbor.slnx");
    let api = root.join("src/Harbor.Api/Harbor.Api.csproj");
    write(
        &api,
        project_xml(
            "    <TargetFramework>net9.0</TargetFramework>\n    <OutputType>Exe</OutputType>",
        ),
    );
    write(
        &slnx,
        r#"<Solution>
  <Folder Name="/src/">
    <Project Path="src\Harbor.Api\Harbor.Api.csproj" />
  </Folder>
</Solution>"#,
    );

    let workspace = discover_dotnet_targets(&slnx);
    assert_eq!(workspace.targets.len(), 2);
    assert_eq!(workspace.targets[0].name, "Harbor.slnx");
    assert_eq!(workspace.targets[0].kind, DotnetTargetKind::Solution);
    assert_eq!(
        workspace.targets[0].member_project_paths,
        vec![fs::canonicalize(&api).unwrap().to_string_lossy().to_string()]
    );
    assert_eq!(workspace.targets[1].name, "Harbor.Api");
    assert!(workspace.targets[1].is_runnable);

    let _ = fs::remove_dir_all(&root);
}

#[test]
fn directory_scan_is_bounded_and_skips_ignored_directories() {
    let root = temp_dir("scan");
    write(
        &root.join("Harbor.App/Harbor.App.csproj"),
        project_xml(
            "    <TargetFramework>net9.0</TargetFramework>\n    <OutputType>Exe</OutputType>",
        ),
    );
    write(
        &root.join("Harbor.Core/Harbor.Core.csproj"),
        project_xml("    <TargetFramework>net8.0</TargetFramework>"),
    );
    write(
        &root.join("bin/Skipped.csproj"),
        project_xml(
            "    <TargetFramework>net9.0</TargetFramework>\n    <OutputType>Exe</OutputType>",
        ),
    );
    write(
        &root.join("obj/Skipped.csproj"),
        project_xml(
            "    <TargetFramework>net9.0</TargetFramework>\n    <OutputType>Exe</OutputType>",
        ),
    );
    write(
        &root.join(".git/Skipped.csproj"),
        project_xml(
            "    <TargetFramework>net9.0</TargetFramework>\n    <OutputType>Exe</OutputType>",
        ),
    );
    write(
        &root.join("node_modules/Skipped.csproj"),
        project_xml(
            "    <TargetFramework>net9.0</TargetFramework>\n    <OutputType>Exe</OutputType>",
        ),
    );
    write(
        &root.join("a/b/c/d/Deep.csproj"),
        project_xml(
            "    <TargetFramework>net9.0</TargetFramework>\n    <OutputType>Exe</OutputType>",
        ),
    );
    write(
        &root.join("a/b/c/d/e/TooDeep.csproj"),
        project_xml(
            "    <TargetFramework>net9.0</TargetFramework>\n    <OutputType>Exe</OutputType>",
        ),
    );
    write(
        &root.join("Harbor.sln"),
        r#"Project("{FAE04EC0-301F-11D3-BF4B-00C04F79EFBC}") = "Harbor.App", "Harbor.App\Harbor.App.csproj", "{1}"
EndProject
"#,
    );

    let workspace = discover_dotnet_targets(&root);
    let names: Vec<&str> = workspace.targets.iter().map(|t| t.name.as_str()).collect();
    assert_eq!(
        names,
        vec!["Harbor.sln", "Deep", "Harbor.App", "Harbor.Core"]
    );
    assert!(!names.contains(&"Skipped"));
    assert!(!names.contains(&"TooDeep"));

    let _ = fs::remove_dir_all(&root);
}

#[test]
fn malformed_or_dtd_project_files_are_reported_without_panicking() {
    let root = temp_dir("malformed");
    let broken = root.join("Broken.csproj");
    write(&broken, "<Project><PropertyGroup>");
    let dtd = root.join("Dtd.csproj");
    write(
        &dtd,
        r#"<!DOCTYPE Project [<!ENTITY xxe SYSTEM "file:///etc/passwd">]>
<Project Sdk="Microsoft.NET.Sdk"><PropertyGroup><TargetFramework>net9.0</TargetFramework></PropertyGroup></Project>"#,
    );

    let workspace = discover_dotnet_targets(&root);
    let broken_target = workspace
        .targets
        .iter()
        .find(|t| t.name == "Broken")
        .expect("broken target kept");
    assert!(broken_target.frameworks.is_empty());
    assert!(!broken_target.is_runnable);
    assert_eq!(
        broken_target.unavailable_reason.as_deref(),
        Some("Project XML could not be parsed")
    );

    let dtd_target = workspace
        .targets
        .iter()
        .find(|t| t.name == "Dtd")
        .expect("dtd target kept");
    assert!(dtd_target.frameworks.is_empty());
    assert_eq!(
        dtd_target.unavailable_reason.as_deref(),
        Some("Project XML could not be parsed")
    );

    let _ = fs::remove_dir_all(&root);
}

#[test]
fn default_selection_falls_back_to_solution_or_library() {
    let root = temp_dir("fallback");
    let lib = root.join("Harbor.Core.csproj");
    write(
        &lib,
        project_xml("    <TargetFramework>net8.0</TargetFramework>"),
    );
    let workspace = discover_dotnet_targets(&lib);
    let default = workspace.default_selection.expect("project default");
    assert_eq!(default.target_id, fs::canonicalize(&lib).unwrap().to_string_lossy());
    assert_eq!(default.configuration, DotnetConfiguration::Debug);
    assert_eq!(default.framework.as_deref(), Some("net8.0"));

    let sln = root.join("Harbor.sln");
    write(&sln, "Microsoft Visual Studio Solution File, Format Version 12.00\n");
    let workspace = discover_dotnet_targets(&sln);
    let names: Vec<&str> = workspace.targets.iter().map(|t| t.name.as_str()).collect();
    assert_eq!(names, vec!["Harbor.sln"]);
    let default = workspace.default_selection.expect("solution default");
    assert_eq!(default.target_id, fs::canonicalize(&sln).unwrap().to_string_lossy());
    assert_eq!(default.configuration, DotnetConfiguration::Debug);
    assert_eq!(default.framework, None);

    let empty = temp_dir("empty");
    let workspace = discover_dotnet_targets(&empty);
    assert!(workspace.targets.is_empty());
    assert_eq!(workspace.default_selection, None);

    let _ = fs::remove_dir_all(&root);
    let _ = fs::remove_dir_all(&empty);
}

#[test]
fn selection_resets_framework_preserves_configuration_and_validates_target() {
    let root = temp_dir("selection");
    let api = root.join("Harbor.Api.csproj");
    let core = root.join("Harbor.Core.csproj");
    let no_fw = root.join("Harbor.NoFw.csproj");
    write(
        &api,
        project_xml(
            "    <TargetFrameworks>net9.0;net8.0</TargetFrameworks>\n    <OutputType>Exe</OutputType>",
        ),
    );
    write(
        &core,
        project_xml(
            "    <TargetFrameworks>net9.0;net7.0</TargetFrameworks>\n    <OutputType>Exe</OutputType>",
        ),
    );
    write(
        &no_fw,
        project_xml("    <OutputType>Exe</OutputType>"),
    );

    let workspace = discover_dotnet_targets(&root);
    let api_target = workspace.targets.iter().find(|t| t.name == "Harbor.Api").unwrap();
    let core_target = workspace.targets.iter().find(|t| t.name == "Harbor.Core").unwrap();
    let no_fw_target = workspace.targets.iter().find(|t| t.name == "Harbor.NoFw").unwrap();

    let current = DotnetTargetSelection {
        target_id: api_target.id.clone(),
        configuration: DotnetConfiguration::Release,
        framework: Some("net8.0".to_string()),
    };

    // Preserve framework across switch and configuration.
    let preserved: DotnetTargetSelectionResult = select_target_combination(
        &workspace,
        Some(&current),
        &api_target.id,
        DotnetConfiguration::Release,
        None,
    );
    assert!(preserved.is_valid);
    assert!(preserved.preserved_configuration);
    assert_eq!(preserved.selection.framework.as_deref(), Some("net8.0"));
    assert_eq!(preserved.framework_reset_notice, None);
    assert_eq!(
        preserved.selection.configuration,
        DotnetConfiguration::Release
    );

    // Reset because Harbor.Core does not target net8.0.
    let reset = select_target_combination(
        &workspace,
        Some(&current),
        &core_target.id,
        DotnetConfiguration::Debug,
        None,
    );
    assert!(reset.is_valid);
    assert!(!reset.preserved_configuration);
    assert_eq!(reset.selection.framework.as_deref(), Some("net9.0"));
    assert_eq!(
        reset.framework_reset_notice.as_deref(),
        Some(
            "Framework reset to net9.0 — Harbor.Core does not target net8.0. Configuration remains Debug."
        )
    );

    // Explicit framework supported.
    let explicit = select_target_combination(
        &workspace,
        Some(&current),
        &core_target.id,
        DotnetConfiguration::Release,
        Some("net7.0"),
    );
    assert_eq!(explicit.selection.framework.as_deref(), Some("net7.0"));
    assert_eq!(explicit.framework_reset_notice, None);

    // Explicit unsupported framework resets and mentions requested framework.
    let explicit_reset = select_target_combination(
        &workspace,
        Some(&current),
        &core_target.id,
        DotnetConfiguration::Debug,
        Some("net6.0"),
    );
    assert_eq!(explicit_reset.selection.framework.as_deref(), Some("net9.0"));
    let notice = explicit_reset.framework_reset_notice.expect("notice");
    assert!(notice.contains("net6.0"));
    assert!(notice.contains("Harbor.Core"));
    assert!(notice.contains("Debug"));

    // Switching to a project with no frameworks clears the framework.
    let cleared = select_target_combination(
        &workspace,
        Some(&current),
        &no_fw_target.id,
        DotnetConfiguration::Debug,
        None,
    );
    assert_eq!(cleared.selection.framework, None);
    assert_eq!(
        cleared.framework_reset_notice.as_deref(),
        Some(
            "Framework cleared — Harbor.NoFw declares no target frameworks. Configuration remains Debug."
        )
    );

    // Target without frameworks or previous choice has no notice.
    let fresh = select_target_combination(
        &workspace,
        None,
        &no_fw_target.id,
        DotnetConfiguration::Debug,
        None,
    );
    assert_eq!(fresh.selection.framework, None);
    assert_eq!(fresh.framework_reset_notice, None);

    // Match by path, not just id.
    let by_path = select_target_combination(
        &workspace,
        None,
        &api_target.path,
        DotnetConfiguration::Debug,
        None,
    );
    assert!(by_path.is_valid);
    assert_eq!(by_path.selection.framework.as_deref(), Some("net9.0"));

    // Unknown target.
    let missing = select_target_combination(
        &workspace,
        Some(&current),
        "/does/not/exist.csproj",
        DotnetConfiguration::Release,
        Some("net9.0"),
    );
    assert!(!missing.is_valid);
    assert_eq!(missing.target, None);
    assert!(missing.preserved_configuration);
    assert_eq!(missing.selection.target_id, "/does/not/exist.csproj");
    assert_eq!(missing.selection.configuration, DotnetConfiguration::Release);
    assert_eq!(missing.selection.framework.as_deref(), Some("net9.0"));

    // Solution target always has None framework.
    let sln = root.join("Harbor.sln");
    write(&sln, "Microsoft Visual Studio Solution File, Format Version 12.00\n");
    let sln_workspace = discover_dotnet_targets(&sln);
    let solution = sln_workspace
        .targets
        .iter()
        .find(|t| t.kind == DotnetTargetKind::Solution)
        .unwrap();
    let solution_selection = select_target_combination(
        &sln_workspace,
        None,
        &solution.id,
        DotnetConfiguration::Debug,
        Some("net9.0"),
    );
    assert!(solution_selection.is_valid);
    assert_eq!(solution_selection.selection.framework, None);
    assert_eq!(solution_selection.framework_reset_notice, None);

    let _ = fs::remove_dir_all(&root);
}

#[test]
fn configuration_as_str_matches_declared_values() {
    assert_eq!(DotnetConfiguration::Debug.as_str(), "Debug");
    assert_eq!(DotnetConfiguration::Release.as_str(), "Release");
}

#[test]
fn detects_test_projects_from_sdk_packages_and_mtp_flags_with_explicit_override() {
    let root = temp_dir("test-detect");

    // MSTest.Sdk with OutputType=Exe and no IsTestProject (mirrors eShop Basket.UnitTests).
    write(
        &root.join("Basket.UnitTests.csproj"),
        r#"<Project Sdk="MSTest.Sdk/3.8.0">
  <PropertyGroup>
    <TargetFramework>net11.0</TargetFramework>
    <OutputType>Exe</OutputType>
  </PropertyGroup>
</Project>"#,
    );

    // Microsoft.NET.Test.Sdk PackageReference.
    write(
        &root.join("SdkRef.Tests.csproj"),
        r#"<Project Sdk="Microsoft.NET.Sdk">
  <PropertyGroup>
    <TargetFramework>net9.0</TargetFramework>
    <OutputType>Exe</OutputType>
  </PropertyGroup>
  <ItemGroup>
    <PackageReference Include="microsoft.net.test.sdk" Version="17.12.0" />
  </ItemGroup>
</Project>"#,
    );

    // xunit.v3 PackageReference.
    write(
        &root.join("XunitV3.Tests.csproj"),
        r#"<Project Sdk="Microsoft.NET.Sdk">
  <PropertyGroup>
    <TargetFramework>net9.0</TargetFramework>
    <OutputType>Exe</OutputType>
  </PropertyGroup>
  <ItemGroup>
    <PackageReference Include="xunit.v3" Version="1.0.0" />
  </ItemGroup>
</Project>"#,
    );

    // xunit.v3.mtp-v2 PackageReference (mirrors eShop FunctionalTests).
    write(
        &root.join("Basket.FunctionalTests.csproj"),
        r#"<Project Sdk="Microsoft.NET.Sdk">
  <PropertyGroup>
    <TargetFramework>net11.0</TargetFramework>
    <OutputType>Exe</OutputType>
  </PropertyGroup>
  <ItemGroup>
    <PackageReference Include="xunit.v3.mtp-v2" />
  </ItemGroup>
</Project>"#,
    );

    // TUnit SDK.
    write(
        &root.join("TUnit.Tests.csproj"),
        r#"<Project Sdk="TUnit/0.12.0">
  <PropertyGroup>
    <TargetFramework>net9.0</TargetFramework>
    <OutputType>Exe</OutputType>
  </PropertyGroup>
</Project>"#,
    );

    // TestingPlatformDotnetTestSupport flag.
    write(
        &root.join("Mtp.Tests.csproj"),
        r#"<Project Sdk="Microsoft.NET.Sdk">
  <PropertyGroup>
    <TargetFramework>net9.0</TargetFramework>
    <OutputType>Exe</OutputType>
    <TestingPlatformDotnetTestSupport>true</TestingPlatformDotnetTestSupport>
  </PropertyGroup>
</Project>"#,
    );

    // Explicit <IsTestProject>false</IsTestProject> overrides auto-detection.
    write(
        &root.join("ExplicitApp.csproj"),
        r#"<Project Sdk="MSTest.Sdk">
  <PropertyGroup>
    <TargetFramework>net9.0</TargetFramework>
    <OutputType>Exe</OutputType>
    <IsTestProject>false</IsTestProject>
  </PropertyGroup>
  <ItemGroup>
    <PackageReference Include="Microsoft.NET.Test.Sdk" />
  </ItemGroup>
</Project>"#,
    );

    let workspace = discover_dotnet_targets(&root);
    let by_name = |name: &str| {
        workspace
            .targets
            .iter()
            .find(|t| t.name == name)
            .unwrap_or_else(|| panic!("missing target {name}"))
    };

    for test_name in [
        "Basket.UnitTests",
        "SdkRef.Tests",
        "XunitV3.Tests",
        "Basket.FunctionalTests",
        "TUnit.Tests",
        "Mtp.Tests",
    ] {
        let target = by_name(test_name);
        assert!(target.is_test_project, "{test_name} should be test project");
        assert!(!target.is_runnable, "{test_name} should not be runnable");
        assert_eq!(
            target.unavailable_reason.as_deref(),
            Some("Test project · run from Test Explorer"),
            "{test_name} unavailable reason"
        );
    }

    let explicit = by_name("ExplicitApp");
    assert!(!explicit.is_test_project);
    assert!(explicit.is_runnable);
    assert_eq!(explicit.unavailable_reason, None);

    let _ = fs::remove_dir_all(&root);
}

#[test]
fn resolves_artifacts_root_from_directory_build_props() {
    let root = temp_dir("artifacts");
    let canonical_root = fs::canonicalize(&root).unwrap();

    // Default artifacts directory when UseArtifactsOutput=true.
    let props = root.join("Directory.Build.props");
    write(
        &props,
        r#"<Project>
  <PropertyGroup>
    <UseArtifactsOutput>true</UseArtifactsOutput>
  </PropertyGroup>
</Project>"#,
    );
    let project = root.join("src/Basket.API/Basket.API.csproj");
    write(&project, project_xml("    <TargetFramework>net11.0</TargetFramework>"));
    assert_eq!(
        resolve_artifacts_root(&project, Some(&canonical_root)),
        Some(canonical_root.join("artifacts"))
    );

    // Custom ArtifactsPath relative to Directory.Build.props.
    write(
        &props,
        r#"<Project>
  <PropertyGroup>
    <UseArtifactsOutput>true</UseArtifactsOutput>
    <ArtifactsPath>custom-out</ArtifactsPath>
  </PropertyGroup>
</Project>"#,
    );
    assert_eq!(
        resolve_artifacts_root(&project, Some(&canonical_root)),
        Some(canonical_root.join("custom-out"))
    );

    // Unresolved MSBuild expression falls back to <props_dir>/artifacts.
    write(
        &props,
        r#"<Project>
  <PropertyGroup>
    <UseArtifactsOutput>true</UseArtifactsOutput>
    <ArtifactsPath>$(MSBuildThisFileDirectory)out</ArtifactsPath>
  </PropertyGroup>
</Project>"#,
    );
    assert_eq!(
        resolve_artifacts_root(&project, Some(&canonical_root)),
        Some(canonical_root.join("artifacts"))
    );

    // UseArtifactsOutput=false disables artifacts output.
    write(
        &props,
        r#"<Project>
  <PropertyGroup>
    <UseArtifactsOutput>false</UseArtifactsOutput>
  </PropertyGroup>
</Project>"#,
    );
    assert_eq!(resolve_artifacts_root(&project, Some(&canonical_root)), None);

    // DTD rejected safely.
    write(
        &props,
        r#"<!DOCTYPE Project [<!ENTITY xxe "bad">]>
<Project><PropertyGroup><UseArtifactsOutput>true</UseArtifactsOutput></PropertyGroup></Project>"#,
    );
    assert_eq!(resolve_artifacts_root(&project, Some(&canonical_root)), None);

    let _ = fs::remove_dir_all(&root);
}

#[test]
fn inherits_properties_and_expands_scalars_from_directory_build_props() {
    let root = temp_dir("props-inherit");
    let root_props = root.join("Directory.Build.props");
    write(
        &root_props,
        r#"<Project>
  <PropertyGroup>
    <DefaultTargetFramework>net9.0</DefaultTargetFramework>
    <TargetFramework>$(DefaultTargetFramework)</TargetFramework>
    <OutputPath>bin\$(MSBuildProjectName)\</OutputPath>
  </PropertyGroup>
</Project>"#,
    );

    // Project omits <TargetFramework> and expands $(MSBuildProjectName) in AssemblyName.
    let api = root.join("src/Actors.Api/Actors.Api.csproj");
    write(
        &api,
        r#"<Project Sdk="Microsoft.NET.Sdk.Web">
  <PropertyGroup>
    <AssemblyName>$(MSBuildProjectName).Host</AssemblyName>
  </PropertyGroup>
</Project>"#,
    );

    // Direct single-project discovery also walks up to Directory.Build.props.
    let direct = discover_dotnet_targets(&api);
    assert_eq!(direct.targets.len(), 1);
    let direct_api = &direct.targets[0];
    assert_eq!(direct_api.frameworks, vec!["net9.0"]);
    assert_eq!(direct_api.assembly_name, "Actors.Api.Host");
    assert_eq!(direct_api.output_path.as_deref(), Some("bin/Actors.Api/"));
    assert!(direct_api.is_runnable);

    // Project overriding TargetFramework wins over ancestor Directory.Build.props.
    let override_proj = root.join("src/Override.App/Override.App.csproj");
    write(
        &override_proj,
        r#"<Project Sdk="Microsoft.NET.Sdk">
  <PropertyGroup>
    <OutputType>Exe</OutputType>
    <TargetFramework>net10.0</TargetFramework>
  </PropertyGroup>
</Project>"#,
    );

    // Nested tests/Directory.Build.props marks child projects as test projects.
    write(
        &root.join("tests/Directory.Build.props"),
        r#"<Project>
  <PropertyGroup>
    <IsTestProject>true</IsTestProject>
  </PropertyGroup>
</Project>"#,
    );
    let nested_test = root.join("tests/Actors.Tests/Actors.Tests.csproj");
    write(
        &nested_test,
        r#"<Project Sdk="Microsoft.NET.Sdk">
  <PropertyGroup>
    <OutputType>Exe</OutputType>
  </PropertyGroup>
</Project>"#,
    );
    let opt_out = root.join("tests/Actors.Harness/Actors.Harness.csproj");
    write(
        &opt_out,
        r#"<Project Sdk="Microsoft.NET.Sdk">
  <PropertyGroup>
    <OutputType>Exe</OutputType>
    <IsTestProject>false</IsTestProject>
  </PropertyGroup>
</Project>"#,
    );

    // Unresolved MSBuild expressions fall back safely to None / file stem.
    let unresolved = root.join("src/Unresolved.App/Unresolved.App.csproj");
    write(
        &unresolved,
        r#"<Project Sdk="Microsoft.NET.Sdk">
  <PropertyGroup>
    <OutputType>Exe</OutputType>
    <OutputPath>$(UnknownOutDir)</OutputPath>
    <AssemblyName>$(UnknownAsm)</AssemblyName>
  </PropertyGroup>
</Project>"#,
    );

    let ws = discover_dotnet_targets(&root);
    let by_name = |name: &str| {
        ws.targets
            .iter()
            .find(|t| t.name == name)
            .unwrap_or_else(|| panic!("missing target {name}"))
    };
    assert_eq!(by_name("Actors.Api").frameworks, vec!["net9.0"]);
    assert_eq!(by_name("Actors.Api").assembly_name, "Actors.Api.Host");
    assert_eq!(by_name("Override.App").frameworks, vec!["net10.0"]);

    let t = by_name("Actors.Tests");
    assert!(t.is_test_project);
    assert!(!t.is_runnable);
    assert_eq!(t.frameworks, vec!["net9.0"]);

    let h = by_name("Actors.Harness");
    assert!(!h.is_test_project);
    assert!(h.is_runnable);

    let u = by_name("Unresolved.App");
    assert_eq!(u.output_path, None);
    assert_eq!(u.assembly_name, "Unresolved.App");

    let _ = fs::remove_dir_all(&root);
}
