// Tests for nuget::references (#101 & #106).
use std::fs;
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicU64, Ordering};

use mink_runtime::nuget::references::{
    NugetVersionProvenance, inspect_references, nuget_inspect_references,
};

static NEXT_ID: AtomicU64 = AtomicU64::new(0);

fn temp_dir(label: &str) -> PathBuf {
    let id = NEXT_ID.fetch_add(1, Ordering::Relaxed);
    let path = std::env::temp_dir().join(format!(
        "mink_nuget_refs_{label}_{}_{}",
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

fn canonical(path: &Path) -> String {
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
        .expect("needle in contents")
}

#[test]
fn inspects_inline_central_override_conditional_and_unresolved_provenance() {
    let root = temp_dir("provenance");
    let build_props_xml = r#"<Project>
  <PropertyGroup>
    <SerilogVersion>4.2.0</SerilogVersion>
  </PropertyGroup>
</Project>"#;
    write(&root.join("Directory.Build.props"), build_props_xml);

    let central_xml = r#"<Project>
  <PropertyGroup>
    <ManagePackageVersionsCentrally>true</ManagePackageVersionsCentrally>
  </PropertyGroup>
  <ItemGroup>
    <PackageVersion Include="Microsoft.EntityFrameworkCore" Version="9.0.3" />
    <PackageVersion Include="Dapper" Version="2.1.66" />
  </ItemGroup>
</Project>"#;
    write(&root.join("Directory.Packages.props"), central_xml);

    let project_xml = r#"<Project Sdk="Microsoft.NET.Sdk">
  <PropertyGroup>
    <TargetFramework>net9.0</TargetFramework>
  </PropertyGroup>
  <ItemGroup>
    <PackageReference Include="Serilog" Version="$(SerilogVersion)" />
    <PackageReference Include="Microsoft.EntityFrameworkCore" />
    <PackageReference Include="Dapper" VersionOverride="2.2.0" />
    <PackageReference Include="FluentValidation" Version="11.11.0" Condition="'$(TargetFramework)' == 'net9.0'" />
    <PackageReference Include="Moq" />
    <PackageReference Include="Npgsql" Version="$(MissingVersion)" />
  </ItemGroup>
</Project>"#;
    let project = root.join("src/Harbor.Api/Harbor.Api.csproj");
    write(&project, project_xml);

    let sibling_xml = r#"<Project Sdk="Microsoft.NET.Sdk">
  <PropertyGroup>
    <TargetFramework>net9.0</TargetFramework>
  </PropertyGroup>
  <ItemGroup>
    <PackageReference Include="Microsoft.EntityFrameworkCore" />
    <PackageReference Include="Dapper" />
  </ItemGroup>
</Project>"#;
    write(
        &root.join("src/Harbor.Data/Harbor.Data.csproj"),
        sibling_xml,
    );
    write(
        &root.join("src/Harbor.Core/Harbor.Core.csproj"),
        r#"<Project Sdk="Microsoft.NET.Sdk">
  <PropertyGroup>
    <TargetFramework>net9.0</TargetFramework>
  </PropertyGroup>
  <ItemGroup>
    <PackageReference Include="Serilog" Version="4.2.0" />
  </ItemGroup>
</Project>"#,
    );

    let report = inspect_references(&project, Some(&root));

    assert_eq!(report.project_path, canonical(&project));
    assert_eq!(report.project_name, "Harbor.Api");
    assert_eq!(report.target_frameworks, vec!["net9.0"]);
    assert!(report.manages_versions_centrally);
    assert_eq!(
        report.central_packages_file.as_deref(),
        Some(canonical(&root.join("Directory.Packages.props")).as_str())
    );
    assert_eq!(report.error, None);
    assert!(report.transitive_dependencies.is_empty());

    let ids: Vec<&str> = report
        .direct_references
        .iter()
        .map(|r| r.package_id.as_str())
        .collect();
    assert_eq!(
        ids,
        vec![
            "Serilog",
            "Microsoft.EntityFrameworkCore",
            "Dapper",
            "FluentValidation",
            "Moq",
            "Npgsql"
        ]
    );

    let by_id = |id: &str| {
        report
            .direct_references
            .iter()
            .find(|r| r.package_id == id)
            .unwrap_or_else(|| panic!("missing reference {id}"))
    };

    let serilog = by_id("Serilog");
    assert_eq!(serilog.provenance, NugetVersionProvenance::Inline);
    assert_eq!(serilog.declared_version.as_deref(), Some("4.2.0"));
    assert_eq!(serilog.resolved_version.as_deref(), Some("4.2.0"));
    assert!(!serilog.is_centrally_managed);
    assert!(serilog.is_editable_direct);
    assert_eq!(serilog.condition, None);
    assert_eq!(serilog.is_condition_active, None);
    assert_eq!(serilog.declared_file_path, canonical(&project));
    assert_eq!(serilog.declared_file_name, "Harbor.Api.csproj");
    assert_eq!(
        serilog.declared_line,
        Some(line_of(project_xml, "Include=\"Serilog\""))
    );
    assert!(serilog.provenance_detail.to_lowercase().contains("inline"));
    assert!(serilog.shared_project_names.is_empty());

    let ef = by_id("Microsoft.EntityFrameworkCore");
    assert_eq!(ef.provenance, NugetVersionProvenance::CentralInherited);
    assert_eq!(ef.declared_version.as_deref(), Some("9.0.3"));
    assert_eq!(ef.resolved_version.as_deref(), Some("9.0.3"));
    assert!(ef.is_centrally_managed);
    assert!(!ef.is_editable_direct);
    assert_eq!(ef.declared_file_name, "Directory.Packages.props");
    assert_eq!(
        ef.declared_file_path,
        canonical(&root.join("Directory.Packages.props"))
    );
    assert_eq!(
        ef.declared_line,
        Some(line_of(central_xml, "Microsoft.EntityFrameworkCore"))
    );
    assert!(ef.provenance_detail.to_lowercase().contains("central"));
    assert_eq!(ef.shared_project_names, vec!["Harbor.Data"]);

    let dapper = by_id("Dapper");
    assert_eq!(dapper.provenance, NugetVersionProvenance::CentralOverride);
    assert_eq!(dapper.declared_version.as_deref(), Some("2.2.0"));
    assert_eq!(dapper.resolved_version.as_deref(), Some("2.2.0"));
    assert!(dapper.is_centrally_managed);
    assert!(dapper.is_editable_direct);
    assert_eq!(dapper.declared_file_name, "Harbor.Api.csproj");
    assert_eq!(
        dapper.declared_line,
        Some(line_of(project_xml, "Include=\"Dapper\""))
    );
    assert!(dapper.provenance_detail.to_lowercase().contains("override"));
    assert_eq!(dapper.shared_project_names, vec!["Harbor.Data"]);

    let fluent = by_id("FluentValidation");
    assert_eq!(fluent.provenance, NugetVersionProvenance::Conditional);
    assert_eq!(fluent.declared_version.as_deref(), Some("11.11.0"));
    assert_eq!(fluent.resolved_version.as_deref(), Some("11.11.0"));
    assert_eq!(
        fluent.condition.as_deref(),
        Some("'$(TargetFramework)' == 'net9.0'")
    );
    assert_eq!(fluent.is_condition_active, Some(true));
    assert!(!fluent.is_centrally_managed);
    assert!(fluent.is_editable_direct);
    assert_eq!(fluent.declared_file_name, "Harbor.Api.csproj");
    assert_eq!(
        fluent.declared_line,
        Some(line_of(project_xml, "Include=\"FluentValidation\""))
    );

    let moq = by_id("Moq");
    assert_eq!(moq.provenance, NugetVersionProvenance::Unresolved);
    assert_eq!(moq.declared_version, None);
    assert_eq!(moq.resolved_version, None);
    assert!(!moq.is_centrally_managed);
    assert!(!moq.is_editable_direct);
    assert!(moq.condition.is_none());
    assert!(moq.provenance_detail.to_lowercase().contains("no version"));

    let npgsql = by_id("Npgsql");
    assert_eq!(npgsql.provenance, NugetVersionProvenance::Unresolved);
    assert_eq!(
        npgsql.declared_version.as_deref(),
        Some("$(MissingVersion)")
    );
    assert_eq!(npgsql.resolved_version, None);
    assert!(npgsql.provenance_detail.contains("MissingVersion"));
    assert_ne!(moq.provenance_detail, npgsql.provenance_detail);

    let _ = fs::remove_dir_all(&root);
}

#[test]
fn separates_projects_and_handles_empty_and_malformed_projects() {
    let root = temp_dir("independent");
    let a_xml = r#"<Project Sdk="Microsoft.NET.Sdk">
  <PropertyGroup><TargetFramework>net9.0</TargetFramework></PropertyGroup>
  <ItemGroup>
    <PackageReference Include="Foo" Version="1.0.0" />
  </ItemGroup>
</Project>"#;
    let b_xml = r#"<Project Sdk="Microsoft.NET.Sdk">
  <PropertyGroup><TargetFramework>net9.0</TargetFramework></PropertyGroup>
  <ItemGroup>
    <PackageReference Include="Foo" Version="2.0.0" />
    <PackageReference Include="Bar" Version="3.0.0" />
  </ItemGroup>
</Project>"#;
    let a = root.join("A/A.csproj");
    let b = root.join("B/B.csproj");
    let empty = root.join("Empty/Empty.csproj");
    let broken = root.join("Broken/Broken.csproj");
    let dtd = root.join("Dtd/Dtd.csproj");
    write(&a, a_xml);
    write(&b, b_xml);
    write(
        &empty,
        r#"<Project Sdk="Microsoft.NET.Sdk">
  <PropertyGroup><TargetFramework>net9.0</TargetFramework></PropertyGroup>
</Project>"#,
    );
    write(&broken, "<Project><ItemGroup>");
    write(
        &dtd,
        r#"<!DOCTYPE Project [<!ENTITY xxe SYSTEM "file:///etc/passwd">]>
<Project Sdk="Microsoft.NET.Sdk"><PropertyGroup><TargetFramework>net9.0</TargetFramework></PropertyGroup></Project>"#,
    );

    let report_a = inspect_references(&a, Some(&root));
    assert_eq!(report_a.error, None);
    assert_eq!(report_a.direct_references.len(), 1);
    assert_eq!(report_a.direct_references[0].package_id, "Foo");
    assert_eq!(
        report_a.direct_references[0].resolved_version.as_deref(),
        Some("1.0.0")
    );

    let report_b = inspect_references(&b, Some(&root));
    assert_eq!(report_b.error, None);
    let pairs: Vec<(&str, Option<&str>)> = report_b
        .direct_references
        .iter()
        .map(|r| (r.package_id.as_str(), r.resolved_version.as_deref()))
        .collect();
    assert_eq!(pairs, vec![("Foo", Some("2.0.0")), ("Bar", Some("3.0.0"))]);

    let report_empty = inspect_references(&empty, Some(&root));
    assert_eq!(report_empty.error, None);
    assert!(report_empty.direct_references.is_empty());
    assert!(report_empty.transitive_dependencies.is_empty());
    assert_eq!(report_empty.target_frameworks, vec!["net9.0"]);
    assert_eq!(report_empty.project_name, "Empty");

    let report_broken = inspect_references(&broken, Some(&root));
    assert!(report_broken.error.is_some());
    assert!(report_broken.direct_references.is_empty());
    assert_eq!(report_broken.project_name, "Broken");

    let report_dtd = inspect_references(&dtd, Some(&root));
    assert!(report_dtd.error.is_some());
    assert!(report_dtd.direct_references.is_empty());

    let missing = inspect_references(&root.join("Missing/Missing.csproj"), Some(&root));
    assert!(missing.error.is_some());
    assert!(missing.direct_references.is_empty());
    assert_eq!(missing.project_name, "Missing");

    let _ = fs::remove_dir_all(&root);
}

#[test]
fn evaluates_tfm_conditions_and_preserves_unknown_conditions() {
    let root = temp_dir("conditions");
    let project_xml = r#"<Project Sdk="Microsoft.NET.Sdk">
  <PropertyGroup>
    <TargetFrameworks>net9.0;net8.0</TargetFrameworks>
  </PropertyGroup>
  <ItemGroup>
    <PackageReference Include="ActivePkg" Version="1.0.0" Condition="'$(TargetFramework)' == 'net9.0'" />
    <PackageReference Include="InactivePkg" Version="2.0.0" Condition="'$(TargetFramework)' == 'net7.0'" />
    <PackageReference Include="UnknownPkg" Version="4.0.0" Condition="'$(Configuration)' == 'Debug'" />
  </ItemGroup>
  <ItemGroup Condition=" '$(TargetFramework)' != 'net9.0' ">
    <PackageReference Include="GroupConditional" Version="3.0.0" />
  </ItemGroup>
</Project>"#;
    let project = root.join("App/App.csproj");
    write(&project, project_xml);

    let report = inspect_references(&project, Some(&root));
    assert_eq!(report.error, None);
    assert_eq!(report.target_frameworks, vec!["net9.0", "net8.0"]);
    let by_id = |id: &str| {
        report
            .direct_references
            .iter()
            .find(|r| r.package_id == id)
            .unwrap_or_else(|| panic!("missing {id}"))
    };

    let active = by_id("ActivePkg");
    assert_eq!(active.provenance, NugetVersionProvenance::Conditional);
    assert_eq!(active.is_condition_active, Some(true));
    assert_eq!(active.resolved_version.as_deref(), Some("1.0.0"));

    let inactive = by_id("InactivePkg");
    assert_eq!(inactive.provenance, NugetVersionProvenance::Conditional);
    assert_eq!(inactive.is_condition_active, Some(false));

    let unknown = by_id("UnknownPkg");
    assert_eq!(unknown.provenance, NugetVersionProvenance::Conditional);
    assert_eq!(unknown.is_condition_active, None);
    assert_eq!(
        unknown.condition.as_deref(),
        Some("'$(Configuration)' == 'Debug'")
    );

    let group = by_id("GroupConditional");
    assert_eq!(group.provenance, NugetVersionProvenance::Conditional);
    assert_eq!(group.is_condition_active, Some(true));
    assert!(
        group
            .condition
            .as_deref()
            .unwrap_or("")
            .contains("TargetFramework")
    );
    assert_eq!(
        group.declared_line,
        Some(line_of(project_xml, "GroupConditional"))
    );

    let _ = fs::remove_dir_all(&root);
}

#[test]
fn inherits_directory_build_props_and_respects_directory_packages_import() {
    let root = temp_dir("inherited");
    let build_props_xml = r#"<Project>
  <PropertyGroup>
    <ContosoVersion>5.4.3</ContosoVersion>
  </PropertyGroup>
  <ItemGroup>
    <PackageReference Include="Contoso.Logging" Version="$(ContosoVersion)" />
  </ItemGroup>
</Project>"#;
    let build_props = root.join("Directory.Build.props");
    write(&build_props, build_props_xml);

    let central_xml = r#"<Project>
  <PropertyGroup>
    <ManagePackageVersionsCentrally>true</ManagePackageVersionsCentrally>
  </PropertyGroup>
  <ItemGroup>
    <PackageVersion Include="CentralPkg" Version="3.1.4" />
  </ItemGroup>
</Project>"#;
    let central = root.join("config/Directory.Packages.props");
    write(&central, central_xml);

    let project_xml = r#"<Project Sdk="Microsoft.NET.Sdk">
  <Import Project="..\..\config\Directory.Packages.props" />
  <PropertyGroup>
    <TargetFramework>net9.0</TargetFramework>
  </PropertyGroup>
  <ItemGroup>
    <PackageReference Include="CentralPkg" />
  </ItemGroup>
</Project>"#;
    let project = root.join("src/App/App.csproj");
    write(&project, project_xml);

    let report = inspect_references(&project, Some(&root));
    assert_eq!(report.error, None);
    assert!(report.manages_versions_centrally);
    assert_eq!(
        report.central_packages_file.as_deref(),
        Some(canonical(&central).as_str())
    );
    assert_eq!(report.direct_references.len(), 2);

    let inherited = report
        .direct_references
        .iter()
        .find(|r| r.package_id == "Contoso.Logging")
        .expect("inherited PackageReference");
    assert_eq!(inherited.provenance, NugetVersionProvenance::Inline);
    assert_eq!(inherited.declared_version.as_deref(), Some("5.4.3"));
    assert_eq!(inherited.resolved_version.as_deref(), Some("5.4.3"));
    assert_eq!(inherited.declared_file_path, canonical(&build_props));
    assert_eq!(inherited.declared_file_name, "Directory.Build.props");
    assert_eq!(
        inherited.declared_line,
        Some(line_of(build_props_xml, "Contoso.Logging"))
    );

    let central_ref = report
        .direct_references
        .iter()
        .find(|r| r.package_id == "CentralPkg")
        .expect("central reference");
    assert_eq!(
        central_ref.provenance,
        NugetVersionProvenance::CentralInherited
    );
    assert_eq!(central_ref.resolved_version.as_deref(), Some("3.1.4"));
    assert_eq!(central_ref.declared_file_path, canonical(&central));
    assert_eq!(
        central_ref.declared_line,
        Some(line_of(central_xml, "CentralPkg"))
    );

    let _ = fs::remove_dir_all(&root);
}

#[test]
fn supports_update_package_references_and_child_version_elements() {
    let root = temp_dir("update");
    let project_xml = r#"<Project Sdk="Microsoft.NET.Sdk">
  <PropertyGroup><TargetFramework>net9.0</TargetFramework></PropertyGroup>
  <ItemGroup>
    <PackageReference Include="Serilog" />
    <PackageReference Update="Serilog" Version="4.2.0" />
    <PackageReference Include="Dapper">
      <Version>2.1.66</Version>
    </PackageReference>
  </ItemGroup>
</Project>"#;
    let project = root.join("App/App.csproj");
    write(&project, project_xml);

    let report = inspect_references(&project, Some(&root));
    assert_eq!(report.error, None);
    assert_eq!(report.direct_references.len(), 2);
    let serilog = report
        .direct_references
        .iter()
        .find(|r| r.package_id == "Serilog")
        .unwrap();
    assert_eq!(serilog.provenance, NugetVersionProvenance::Inline);
    assert_eq!(serilog.resolved_version.as_deref(), Some("4.2.0"));
    assert_eq!(serilog.declared_version.as_deref(), Some("4.2.0"));

    let dapper = report
        .direct_references
        .iter()
        .find(|r| r.package_id == "Dapper")
        .unwrap();
    assert_eq!(dapper.provenance, NugetVersionProvenance::Inline);
    assert_eq!(dapper.declared_version.as_deref(), Some("2.1.66"));
    assert_eq!(dapper.resolved_version.as_deref(), Some("2.1.66"));

    let _ = fs::remove_dir_all(&root);
}

#[test]
fn reads_transitive_dependencies_and_shortest_chains_from_project_assets() {
    let root = temp_dir("transitive");
    let project_xml = r#"<Project Sdk="Microsoft.NET.Sdk">
  <PropertyGroup><TargetFramework>net9.0</TargetFramework></PropertyGroup>
  <ItemGroup>
    <PackageReference Include="dapper" Version="2.1.66" />
  </ItemGroup>
</Project>"#;
    let project = root.join("Harbor.Api/Harbor.Api.csproj");
    write(&project, project_xml);
    let assets = r#"{
  "version": 3,
  "targets": {
    "net9.0": {
      "Dapper/2.1.66": {
        "type": "package"
      },
      "Harbor.Data/1.0.0": {
        "type": "project",
        "dependencies": {
          "Serilog.Sinks.Console": "6.0.0"
        }
      },
      "Serilog.Sinks.Console/6.0.0": {
        "type": "package",
        "dependencies": {
          "Serilog": "4.2.0"
        }
      },
      "Serilog/4.2.0": {
        "type": "package"
      }
    }
  },
  "libraries": {
    "Dapper/2.1.66": { "type": "package" },
    "Harbor.Data/1.0.0": { "type": "project" },
    "Serilog.Sinks.Console/6.0.0": { "type": "package" },
    "Serilog/4.2.0": { "type": "package" }
  }
}"#;
    write(
        &project.parent().unwrap().join("obj/project.assets.json"),
        assets,
    );

    let report = inspect_references(&project, Some(&root));
    assert_eq!(report.error, None);
    assert_eq!(report.direct_references.len(), 1);
    assert_eq!(report.direct_references[0].package_id, "dapper");

    let transitive_ids: Vec<&str> = report
        .transitive_dependencies
        .iter()
        .map(|t| t.package_id.as_str())
        .collect();
    assert_eq!(transitive_ids, vec!["Serilog", "Serilog.Sinks.Console"]);
    assert!(
        !transitive_ids
            .iter()
            .any(|id| id.eq_ignore_ascii_case("Dapper"))
    );

    let serilog = report
        .transitive_dependencies
        .iter()
        .find(|t| t.package_id == "Serilog")
        .expect("Serilog transitive");
    assert_eq!(serilog.resolved_version, "4.2.0");
    assert_eq!(serilog.required_by, "Serilog.Sinks.Console 6.0.0");
    assert_eq!(
        serilog.required_by_detail,
        "From Harbor.Data project reference"
    );
    assert_eq!(
        serilog.resolution_chain,
        vec![
            "Harbor.Api",
            "Harbor.Data",
            "Serilog.Sinks.Console 6.0.0",
            "Serilog 4.2.0"
        ]
    );

    let sinks = report
        .transitive_dependencies
        .iter()
        .find(|t| t.package_id == "Serilog.Sinks.Console")
        .expect("Sinks.Console transitive");
    assert_eq!(sinks.resolved_version, "6.0.0");
    assert_eq!(sinks.required_by, "Harbor.Data");
    assert_eq!(
        sinks.resolution_chain,
        vec!["Harbor.Api", "Harbor.Data", "Serilog.Sinks.Console 6.0.0"]
    );

    let _ = fs::remove_dir_all(&root);
}

#[test]
fn handles_missing_or_malformed_assets_without_failing_direct_inspection() {
    let root = temp_dir("bad-assets");
    let project_xml = r#"<Project Sdk="Microsoft.NET.Sdk">
  <PropertyGroup><TargetFramework>net9.0</TargetFramework></PropertyGroup>
  <ItemGroup>
    <PackageReference Include="Serilog" Version="4.2.0" />
  </ItemGroup>
</Project>"#;
    let project = root.join("App/App.csproj");
    write(&project, project_xml);
    write(
        &project.parent().unwrap().join("obj/project.assets.json"),
        "{ not valid json",
    );

    let report = inspect_references(&project, Some(&root));
    assert_eq!(report.error, None);
    assert_eq!(report.direct_references.len(), 1);
    assert_eq!(report.direct_references[0].package_id, "Serilog");
    assert!(report.transitive_dependencies.is_empty());

    let _ = fs::remove_dir_all(&root);
}

#[test]
fn nuget_inspect_references_uniffi_entrypoint_accepts_strings() {
    let root = temp_dir("entrypoint");
    let project = root.join("App/App.csproj");
    write(
        &project,
        r#"<Project Sdk="Microsoft.NET.Sdk">
  <PropertyGroup><TargetFramework>net9.0</TargetFramework></PropertyGroup>
  <ItemGroup>
    <PackageReference Include="Serilog" Version="4.2.0" />
  </ItemGroup>
</Project>"#,
    );

    let report = nuget_inspect_references(
        project.to_string_lossy().into_owned(),
        Some(root.to_string_lossy().into_owned()),
    );
    assert_eq!(report.error, None);
    assert_eq!(report.project_name, "App");
    assert_eq!(report.direct_references.len(), 1);

    let _ = fs::remove_dir_all(&root);
}

// MARK: - Offline local NuGet cache metadata (#100–#106)

use std::ffi::OsString;
use std::sync::Mutex;

use mink_runtime::nuget::metadata::read_local_package_metadata_from;

static NUGET_PACKAGES_ENV_LOCK: Mutex<()> = Mutex::new(());

struct NugetPackagesEnvGuard {
    previous: Option<OsString>,
}

impl NugetPackagesEnvGuard {
    fn set(path: &Path) -> Self {
        let previous = std::env::var_os("NUGET_PACKAGES");
        unsafe {
            std::env::set_var("NUGET_PACKAGES", path);
        }
        Self { previous }
    }
}

impl Drop for NugetPackagesEnvGuard {
    fn drop(&mut self) {
        unsafe {
            match &self.previous {
                Some(value) => std::env::set_var("NUGET_PACKAGES", value),
                None => std::env::remove_var("NUGET_PACKAGES"),
            }
        }
    }
}

#[test]
fn local_cache_nuspec_metadata_extracts_fields_assets_and_dependency_groups() {
    let root = temp_dir("local-metadata");
    let global = root.join("global-packages");
    let package_dir = global.join("newtonsoft.json").join("13.0.3");
    write(
        &package_dir.join("newtonsoft.json.nuspec"),
        r#"<?xml version="1.0" encoding="utf-8"?>
<package xmlns="http://schemas.microsoft.com/packaging/2013/05/nuspec.xsd">
  <metadata>
    <id>Newtonsoft.Json</id>
    <version>13.0.3</version>
    <authors>James Newton-King</authors>
    <owners>JamesNK, Newtonsoft</owners>
    <description>Json.NET is a popular high-performance JSON framework for .NET</description>
    <projectUrl>https://www.newtonsoft.com/json</projectUrl>
    <license type="expression">MIT</license>
    <licenseUrl>https://licenses.nuget.org/MIT</licenseUrl>
    <icon>icon.png</icon>
    <readme>docs/README.md</readme>
    <repository type="git" url="https://github.com/JamesNK/Newtonsoft.Json" />
    <tags>json, json.net   high-performance</tags>
    <dependencies>
      <group targetFramework="net8.0">
        <dependency id="System.Text.Json" version="8.0.0" />
        <dependency id="Microsoft.Extensions.Logging" version="[8.0.0, 9.0.0)" />
      </group>
      <group targetFramework=".NETStandard2.0">
        <dependency id="System.Buffers" version="4.5.1" />
      </group>
      <dependency id="Ungrouped.Lib" version="1.2.3" />
    </dependencies>
  </metadata>
</package>
"#,
    );
    write(&package_dir.join("icon.png"), b"png-bytes");
    write(
        &package_dir.join("docs/README.md"),
        "# Newtonsoft.Json\nRead me for Newtonsoft.Json.",
    );

    let metadata = read_local_package_metadata_from(&global, "Newtonsoft.Json", "13.0.3")
        .expect("metadata from local cache");
    assert_eq!(metadata.authors.as_deref(), Some("James Newton-King"));
    assert_eq!(metadata.owners.as_deref(), Some("JamesNK, Newtonsoft"));
    assert_eq!(
        metadata.description.as_deref(),
        Some("Json.NET is a popular high-performance JSON framework for .NET")
    );
    assert_eq!(metadata.license_expression.as_deref(), Some("MIT"));
    assert_eq!(
        metadata.license_url.as_deref(),
        Some("https://licenses.nuget.org/MIT")
    );
    assert_eq!(
        metadata.project_url.as_deref(),
        Some("https://www.newtonsoft.com/json")
    );
    assert_eq!(
        metadata.repository_url.as_deref(),
        Some("https://github.com/JamesNK/Newtonsoft.Json")
    );
    assert_eq!(
        metadata.tags,
        vec!["json", "json.net", "high-performance"]
    );
    assert_eq!(metadata.published, None);
    assert_eq!(
        metadata.icon_path.as_deref(),
        Some(canonical(&package_dir.join("icon.png")).as_str())
    );
    assert_eq!(
        metadata.readme_content.as_deref(),
        Some("# Newtonsoft.Json\nRead me for Newtonsoft.Json.")
    );
    assert_eq!(metadata.dependency_groups.len(), 3);
    assert_eq!(metadata.dependency_groups[0].target_framework, "");
    assert_eq!(
        metadata.dependency_groups[0].dependencies[0].package_id,
        "Ungrouped.Lib"
    );
    assert_eq!(
        metadata.dependency_groups[0].dependencies[0].version_range,
        "1.2.3"
    );
    assert_eq!(metadata.dependency_groups[1].target_framework, "net8.0");
    assert_eq!(
        metadata.dependency_groups[1]
            .dependencies
            .iter()
            .map(|dep| (dep.package_id.as_str(), dep.version_range.as_str()))
            .collect::<Vec<_>>(),
        vec![
            ("System.Text.Json", "8.0.0"),
            ("Microsoft.Extensions.Logging", "[8.0.0, 9.0.0)")
        ]
    );
    assert_eq!(
        metadata.dependency_groups[2].target_framework,
        ".NETStandard2.0"
    );
    assert_eq!(
        metadata.dependency_groups[2].dependencies[0].package_id,
        "System.Buffers"
    );

    // Lookup is case-insensitive for package ID and version.
    let again = read_local_package_metadata_from(&global, "newtonsoft.JSON", "13.0.3")
        .expect("case-insensitive lookup");
    assert_eq!(again, metadata);

    assert_eq!(
        read_local_package_metadata_from(&global, "Newtonsoft.Json", "9.0.1"),
        None
    );

    let _ = fs::remove_dir_all(&root);
}

#[test]
fn local_cache_metadata_rejects_traversal_and_bounds_readme_and_rejects_dtd() {
    let root = temp_dir("local-metadata-safety");
    let global = root.join("global-packages");
    let outside_png = root.join("secret.png");
    let outside_md = root.join("secret.md");
    write(&outside_png, b"outside-icon");
    write(&outside_md, b"outside-readme");

    let traversal_dir = global.join("trav.pkg").join("1.0.0");
    write(
        &traversal_dir.join("trav.pkg.nuspec"),
        r#"<package><metadata>
  <id>Trav.Pkg</id><version>1.0.0</version>
  <authors>Traversal</authors>
  <icon>../secret.png</icon>
  <readme>..\secret.md</readme>
</metadata></package>"#,
    );
    let metadata = read_local_package_metadata_from(&global, "Trav.Pkg", "1.0.0")
        .expect("metadata still parsed");
    assert_eq!(metadata.authors.as_deref(), Some("Traversal"));
    assert_eq!(metadata.icon_path, None);
    assert_eq!(metadata.readme_content, None);

    let absolute_dir = global.join("abs.pkg").join("1.0.0");
    write(
        &absolute_dir.join("abs.pkg.nuspec"),
        format!(
            r#"<package><metadata>
  <id>Abs.Pkg</id><version>1.0.0</version>
  <icon>{}</icon>
  <readme>{}</readme>
</metadata></package>"#,
            outside_png.display(),
            outside_md.display()
        ),
    );
    let metadata = read_local_package_metadata_from(&global, "Abs.Pkg", "1.0.0")
        .expect("metadata still parsed");
    assert_eq!(metadata.icon_path, None);
    assert_eq!(metadata.readme_content, None);

    // README reads are bounded to 64 KiB.
    let bounded_dir = global.join("bounded.pkg").join("1.0.0");
    write(
        &bounded_dir.join("bounded.pkg.nuspec"),
        r#"<package><metadata>
  <id>Bounded.Pkg</id><version>1.0.0</version>
  <readme>README.md</readme>
</metadata></package>"#,
    );
    let large_readme = "a".repeat(70 * 1024);
    write(&bounded_dir.join("README.md"), &large_readme);
    let metadata = read_local_package_metadata_from(&global, "Bounded.Pkg", "1.0.0")
        .expect("bounded metadata");
    let readme = metadata.readme_content.expect("bounded readme");
    assert_eq!(readme.len(), 64 * 1024);
    assert!(readme.bytes().all(|byte| byte == b'a'));

    // DTD/entity declarations and malformed XML are rejected.
    let dtd_dir = global.join("dtd.pkg").join("1.0.0");
    write(
        &dtd_dir.join("dtd.pkg.nuspec"),
        r#"<?xml version="1.0"?>
<!DOCTYPE package [ <!ENTITY xxe SYSTEM "file:///etc/passwd"> ]>
<package><metadata><id>Dtd.Pkg</id><version>1.0.0</version><description>&xxe;</description></metadata></package>"#,
    );
    assert_eq!(
        read_local_package_metadata_from(&global, "Dtd.Pkg", "1.0.0"),
        None
    );

    let malformed_dir = global.join("bad.pkg").join("1.0.0");
    write(
        &malformed_dir.join("bad.pkg.nuspec"),
        "<package><metadata><id>Bad.Pkg</id>",
    );
    assert_eq!(
        read_local_package_metadata_from(&global, "Bad.Pkg", "1.0.0"),
        None
    );

    let _ = fs::remove_dir_all(&root);
}

#[test]
fn references_attach_offline_local_cache_metadata_when_resolved_version_is_known() {
    let _lock = NUGET_PACKAGES_ENV_LOCK
        .lock()
        .unwrap_or_else(|poisoned| poisoned.into_inner());
    let root = temp_dir("references-local-metadata");
    let global = root.join("global-packages");
    let _env = NugetPackagesEnvGuard::set(&global);

    let direct_dir = global.join("acme.widgets").join("2.5.0");
    write(
        &direct_dir.join("acme.widgets.nuspec"),
        r#"<package><metadata>
  <id>Acme.Widgets</id><version>2.5.0</version>
  <authors>Acme Team</authors>
  <description>Widgets for Acme</description>
  <license type="expression">MIT</license>
  <readme>README.md</readme>
  <tags>widgets acme</tags>
</metadata></package>"#,
    );
    write(&direct_dir.join("README.md"), "Acme Widgets readme");

    let transitive_dir = global.join("acme.transitive").join("1.0.0");
    write(
        &transitive_dir.join("acme.transitive.nuspec"),
        r#"<package><metadata>
  <id>Acme.Transitive</id><version>1.0.0</version>
  <authors>Acme Locks</authors>
  <description>Transitive dependency</description>
</metadata></package>"#,
    );

    let project = root.join("App/App.csproj");
    write(
        &project,
        r#"<Project Sdk="Microsoft.NET.Sdk">
  <PropertyGroup><TargetFramework>net9.0</TargetFramework></PropertyGroup>
  <ItemGroup>
    <PackageReference Include="Acme.Widgets" Version="2.5.0" />
    <PackageReference Include="Acme.Missing" />
  </ItemGroup>
</Project>
"#,
    );
    write(
        &root.join("App/obj/project.assets.json"),
        r#"{
  "version": 3,
  "targets": {
    "net9.0": {
      "Acme.Widgets/2.5.0": {
        "type": "package",
        "dependencies": { "Acme.Transitive": "1.0.0" }
      },
      "Acme.Transitive/1.0.0": { "type": "package" }
    }
  },
  "libraries": {
    "Acme.Widgets/2.5.0": { "type": "package" },
    "Acme.Transitive/1.0.0": { "type": "package" }
  }
}
"#,
    );

    let report = inspect_references(&project, Some(&root));
    assert_eq!(report.error, None);

    let widgets = report
        .direct_references
        .iter()
        .find(|reference| reference.package_id == "Acme.Widgets")
        .expect("Acme.Widgets reference");
    let metadata = widgets.metadata.as_ref().expect("local metadata attached");
    assert_eq!(metadata.authors.as_deref(), Some("Acme Team"));
    assert_eq!(metadata.description.as_deref(), Some("Widgets for Acme"));
    assert_eq!(metadata.license_expression.as_deref(), Some("MIT"));
    assert_eq!(metadata.tags, vec!["widgets", "acme"]);
    assert_eq!(metadata.readme_content.as_deref(), Some("Acme Widgets readme"));

    let missing = report
        .direct_references
        .iter()
        .find(|reference| reference.package_id == "Acme.Missing")
        .expect("Acme.Missing reference");
    assert_eq!(missing.metadata, None);

    assert_eq!(report.transitive_dependencies.len(), 1);
    let transitive = &report.transitive_dependencies[0];
    assert_eq!(transitive.package_id, "Acme.Transitive");
    let transitive_metadata = transitive
        .metadata
        .as_ref()
        .expect("transitive local metadata attached");
    assert_eq!(transitive_metadata.authors.as_deref(), Some("Acme Locks"));
    assert_eq!(
        transitive_metadata.description.as_deref(),
        Some("Transitive dependency")
    );

    let _ = fs::remove_dir_all(&root);
}
