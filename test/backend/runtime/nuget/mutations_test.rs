// Tests for nuget::mutations (#103 install, #105 update, #106 remove).
use std::fs;
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};
use std::sync::mpsc;
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant};

use mink_runtime::events::{
    Event, NugetMutationKind, NugetMutationState, NugetMutationStep, NugetUpdateCheckState,
};
use mink_runtime::nuget::mutations::{
    NugetBatchUpdateRequest, NugetInstallRequest, NugetRemoveRequest, NugetUpdateRequest,
    RestoreOutcome, nuget_preview_update, perform_batch_update, perform_install, perform_remove,
    perform_update,
};
use mink_runtime::nuget::references::NugetVersionProvenance;
use mink_runtime::tools::WorkspaceTools;

static NEXT_ID: AtomicU64 = AtomicU64::new(0);

fn temp_dir(label: &str) -> PathBuf {
    let id = NEXT_ID.fetch_add(1, Ordering::Relaxed);
    let path = std::env::temp_dir().join(format!(
        "mink_nuget_mut_{label}_{}_{}",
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

fn setup_workspace(label: &str) -> (PathBuf, PathBuf, PathBuf) {
    let root = temp_dir(label);
    let workspace = root.join("workspace");
    let feed = root.join("feed");
    fs::create_dir_all(&workspace).unwrap();
    fs::create_dir_all(&feed).unwrap();
    write(
        &workspace.join("NuGet.Config"),
        format!(
            r#"<configuration>
  <packageSources>
    <clear />
    <add key="local" value="{}" />
  </packageSources>
</configuration>
"#,
            feed.display()
        ),
    );
    (root, workspace, feed)
}

fn restore_ok(_workspace: &Path, _project: &Path, _cancel: &AtomicBool) -> RestoreOutcome {
    RestoreOutcome::Succeeded
}

fn collect_install(
    workspace: &Path,
    request: &NugetInstallRequest,
    restore: &dyn Fn(&Path, &Path, &AtomicBool) -> RestoreOutcome,
) -> (Vec<mink_runtime::events::NugetMutationEvent>, mink_runtime::events::NugetMutationEvent) {
    let cancel = AtomicBool::new(false);
    let mut events = Vec::new();
    let final_event = perform_install(workspace, request, 7, &cancel, restore, &mut |event| {
        events.push(event.clone())
    });
    (events, final_event)
}

fn collect_update(
    workspace: &Path,
    request: &NugetUpdateRequest,
    restore: &dyn Fn(&Path, &Path, &AtomicBool) -> RestoreOutcome,
) -> (Vec<mink_runtime::events::NugetMutationEvent>, mink_runtime::events::NugetMutationEvent) {
    let cancel = AtomicBool::new(false);
    let mut events = Vec::new();
    let final_event = perform_update(workspace, request, 8, &cancel, restore, &mut |event| {
        events.push(event.clone())
    });
    (events, final_event)
}

fn collect_batch_update(
    workspace: &Path,
    request: &NugetBatchUpdateRequest,
    restore: &dyn Fn(&Path, &Path, &AtomicBool) -> RestoreOutcome,
) -> (Vec<mink_runtime::events::NugetMutationEvent>, mink_runtime::events::NugetMutationEvent) {
    let cancel = AtomicBool::new(false);
    let mut events = Vec::new();
    let final_event =
        perform_batch_update(workspace, request, 12, &cancel, restore, &mut |event| {
            events.push(event.clone())
        });
    (events, final_event)
}

fn collect_remove(
    workspace: &Path,
    request: &NugetRemoveRequest,
    restore: &dyn Fn(&Path, &Path, &AtomicBool) -> RestoreOutcome,
) -> (Vec<mink_runtime::events::NugetMutationEvent>, mink_runtime::events::NugetMutationEvent) {
    let cancel = AtomicBool::new(false);
    let mut events = Vec::new();
    let final_event = perform_remove(workspace, request, 9, &cancel, restore, &mut |event| {
        events.push(event.clone())
    });
    (events, final_event)
}

const TWO_PACKAGE_PROJECT: &str = r#"<Project Sdk="Microsoft.NET.Sdk">
  <PropertyGroup>
    <TargetFramework>net9.0</TargetFramework>
  </PropertyGroup>
  <ItemGroup>
    <PackageReference Include="Alpha" Version="1.0.0" />
    <PackageReference Include="Beta" Version="2.0.0" />
  </ItemGroup>
</Project>
"#;

#[test]
fn install_adds_one_reference_to_selected_project_and_leaves_siblings_untouched() {
    let (root, workspace, _feed) = setup_workspace("install-inline");
    let project = workspace.join("src/App/App.csproj");
    let sibling = workspace.join("src/Other/Other.csproj");
    write(&project, TWO_PACKAGE_PROJECT);
    write(&sibling, TWO_PACKAGE_PROJECT);
    let sibling_before = fs::read(&sibling).unwrap();
    let restore_calls = Arc::new(Mutex::new(Vec::new()));
    let calls = Arc::clone(&restore_calls);
    let restore = move |ws: &Path, proj: &Path, _: &AtomicBool| {
        calls
            .lock()
            .unwrap_or_else(|p| p.into_inner())
            .push((ws.to_path_buf(), proj.to_path_buf()));
        RestoreOutcome::Succeeded
    };

    let request = NugetInstallRequest {
        project_path: project.to_string_lossy().into_owned(),
        package_id: "Gamma".into(),
        version: "3.1.4".into(),
        source_key: "local".into(),
    };
    let (events, final_event) = collect_install(&workspace, &request, &restore);
    assert_eq!(final_event.kind, NugetMutationKind::Install);
    assert_eq!(final_event.state, NugetMutationState::Succeeded);
    assert_eq!(final_event.step, NugetMutationStep::Done);
    assert_eq!(final_event.operation_id, 7);
    assert_eq!(final_event.project_path, canonical(&project));
    assert_eq!(final_event.project_name, "App");
    assert_eq!(final_event.package_id, "Gamma");
    assert_eq!(final_event.source_key.as_deref(), Some("local"));
    assert_eq!(final_event.target_version.as_deref(), Some("3.1.4"));
    assert!(final_event.file_modified);
    assert!(final_event.verified);
    assert_eq!(events.last(), Some(&final_event));
    assert!(events.iter().any(|event| {
        event.state == NugetMutationState::Running && event.step == NugetMutationStep::ReadConfig
    }));
    assert!(events.iter().any(|event| {
        event.state == NugetMutationState::Running && event.step == NugetMutationStep::WriteFile
    }));
    assert!(events.iter().any(|event| {
        event.state == NugetMutationState::Running && event.step == NugetMutationStep::RestoreVerify
    }));

    let updated = fs::read_to_string(&project).unwrap();
    assert_eq!(updated.matches("Include=\"Gamma\"").count(), 1);
    assert!(updated.contains(r#"<PackageReference Include="Gamma" Version="3.1.4" />"#));
    assert!(updated.contains(r#"<PackageReference Include="Alpha" Version="1.0.0" />"#));
    assert!(updated.contains(r#"<PackageReference Include="Beta" Version="2.0.0" />"#));
    assert_eq!(fs::read(&sibling).unwrap(), sibling_before);
    assert_eq!(restore_calls.lock().unwrap().len(), 1);
    assert_eq!(restore_calls.lock().unwrap()[0].1, project);

    // Installing the same package again updates the version without duplicating it.
    let request_again = NugetInstallRequest {
        project_path: project.to_string_lossy().into_owned(),
        package_id: "Gamma".into(),
        version: "4.0.0".into(),
        source_key: "local".into(),
    };
    let (_, second) = collect_install(&workspace, &request_again, &restore_ok);
    assert_eq!(second.state, NugetMutationState::Succeeded);
    let updated = fs::read_to_string(&project).unwrap();
    assert_eq!(updated.matches("Include=\"Gamma\"").count(), 1);
    assert!(updated.contains(r#"<PackageReference Include="Gamma" Version="4.0.0" />"#));
    assert!(!updated.contains("3.1.4"));

    let _ = fs::remove_dir_all(&root);
}

#[test]
fn install_preserves_crlf_line_endings() {
    let (root, workspace, _feed) = setup_workspace("install-crlf");
    let project = workspace.join("src/App/App.csproj");
    let crlf = TWO_PACKAGE_PROJECT.replace('\n', "\r\n");
    write(&project, &crlf);
    let request = NugetInstallRequest {
        project_path: project.to_string_lossy().into_owned(),
        package_id: "Gamma".into(),
        version: "1.2.3".into(),
        source_key: "local".into(),
    };
    let (_, final_event) = collect_install(&workspace, &request, &restore_ok);
    assert_eq!(final_event.state, NugetMutationState::Succeeded);
    let updated = fs::read_to_string(&project).unwrap();
    assert!(updated.contains("\r\n"));
    assert!(
        !updated.replace("\r\n", "").contains('\n'),
        "no bare LF should be introduced when editing a CRLF file"
    );
    assert!(updated.contains(r#"<PackageReference Include="Gamma" Version="1.2.3" />"#));
    let _ = fs::remove_dir_all(&root);
}

#[test]
fn install_with_central_package_management_updates_props_and_reference() {
    let (root, workspace, _feed) = setup_workspace("install-cpm");
    let props = workspace.join("Directory.Packages.props");
    let props_xml = r#"<Project>
  <PropertyGroup>
    <ManagePackageVersionsCentrally>true</ManagePackageVersionsCentrally>
  </PropertyGroup>
  <ItemGroup>
    <PackageVersion Include="Alpha" Version="1.0.0" />
  </ItemGroup>
</Project>
"#;
    write(&props, props_xml);
    let project = workspace.join("src/App/App.csproj");
    let sibling = workspace.join("src/Other/Other.csproj");
    let project_xml = r#"<Project Sdk="Microsoft.NET.Sdk">
  <PropertyGroup>
    <TargetFramework>net9.0</TargetFramework>
  </PropertyGroup>
  <ItemGroup>
    <PackageReference Include="Alpha" />
  </ItemGroup>
</Project>
"#;
    write(&project, project_xml);
    write(&sibling, project_xml);
    let sibling_before = fs::read(&sibling).unwrap();

    let request = NugetInstallRequest {
        project_path: project.to_string_lossy().into_owned(),
        package_id: "Gamma".into(),
        version: "3.0.0".into(),
        source_key: "local".into(),
    };
    let (_, final_event) = collect_install(&workspace, &request, &restore_ok);
    assert_eq!(final_event.state, NugetMutationState::Succeeded);
    assert!(final_event.file_modified);
    assert!(final_event.verified);
    assert_eq!(
        final_event.declaration_file_name.as_deref(),
        Some("Directory.Packages.props")
    );

    let props_after = fs::read_to_string(&props).unwrap();
    assert_eq!(props_after.matches("Include=\"Gamma\"").count(), 1);
    assert!(props_after.contains(r#"<PackageVersion Include="Gamma" Version="3.0.0" />"#));
    assert!(props_after.contains(r#"<PackageVersion Include="Alpha" Version="1.0.0" />"#));
    let project_after = fs::read_to_string(&project).unwrap();
    assert!(project_after.contains(r#"<PackageReference Include="Gamma" />"#));
    assert!(!project_after.contains(r#"Include="Gamma" Version="#));
    assert_eq!(fs::read(&sibling).unwrap(), sibling_before);

    // Existing central PackageVersion is updated in place, not duplicated.
    let update_request = NugetInstallRequest {
        project_path: project.to_string_lossy().into_owned(),
        package_id: "Alpha".into(),
        version: "2.0.0".into(),
        source_key: "local".into(),
    };
    let (_, second) = collect_install(&workspace, &update_request, &restore_ok);
    assert_eq!(second.state, NugetMutationState::Succeeded);
    let props_after = fs::read_to_string(&props).unwrap();
    assert_eq!(props_after.matches("Include=\"Alpha\"").count(), 1);
    assert!(props_after.contains(r#"<PackageVersion Include="Alpha" Version="2.0.0" />"#));
    let _ = fs::remove_dir_all(&root);
}

#[test]
fn install_restore_failure_after_write_reports_failed_with_sanitized_details() {
    let (root, workspace, _feed) = setup_workspace("install-fail");
    let project = workspace.join("src/App/App.csproj");
    write(&project, TWO_PACKAGE_PROJECT);
    let restore = |_: &Path, _: &Path, _: &AtomicBool| RestoreOutcome::Failed {
        summary: "Restore failed for https://user:pass@feed.example/v3?token=secret".into(),
        detail: Some(
            "error: Password=supersecret\nAuthorization: Bearer leakedtoken\nGET https://bob:hunter2@feed.example/x?api_key=hidden"
                .into(),
        ),
    };
    let request = NugetInstallRequest {
        project_path: project.to_string_lossy().into_owned(),
        package_id: "Gamma".into(),
        version: "1.0.0".into(),
        source_key: "local".into(),
    };
    let (events, final_event) = collect_install(&workspace, &request, &restore);
    assert_eq!(final_event.state, NugetMutationState::Failed);
    assert_eq!(final_event.step, NugetMutationStep::RestoreVerify);
    assert!(!final_event.verified);
    assert!(final_event.file_modified);
    assert_eq!(events.last(), Some(&final_event));
    assert!(!final_event.summary.is_empty());
    let summary = final_event.summary.clone();
    assert!(!summary.contains("secret"));
    assert!(!summary.contains("user:pass"));
    assert!(!summary.contains("hunter2"));
    let detail = final_event.detail.clone().unwrap_or_default();
    assert!(!detail.contains("supersecret"));
    assert!(!detail.contains("leakedtoken"));
    assert!(!detail.contains("hunter2"));
    assert!(!detail.contains("hidden"));
    assert!(detail.contains("[redacted]"));
    // The file was written before restore failed, so the caller can refresh state.
    assert!(fs::read_to_string(&project)
        .unwrap()
        .contains(r#"<PackageReference Include="Gamma" Version="1.0.0" />"#));
    let _ = fs::remove_dir_all(&root);
}

#[test]
fn install_rejects_disabled_source_invalid_project_and_empty_version_without_writing() {
    let (root, workspace, _feed) = setup_workspace("install-invalid");
    // Disable the local source to verify enabled-source validation.
    write(
        &workspace.join("NuGet.Config"),
        r#"<configuration>
  <packageSources>
    <clear />
    <add key="local" value="/tmp/irrelevant" />
  </packageSources>
  <disabledPackageSources>
    <add key="local" value="true" />
  </disabledPackageSources>
</configuration>
"#,
    );
    let project = workspace.join("src/App/App.csproj");
    write(&project, TWO_PACKAGE_PROJECT);
    let before = fs::read(&project).unwrap();
    let cancel = AtomicBool::new(false);
    let restore_calls = Arc::new(Mutex::new(0usize));
    let calls = Arc::clone(&restore_calls);
    let restore = move |_: &Path, _: &Path, _: &AtomicBool| {
        *calls.lock().unwrap_or_else(|p| p.into_inner()) += 1;
        RestoreOutcome::Succeeded
    };
    let mut events = Vec::new();
    let event = perform_install(
        &workspace,
        &NugetInstallRequest {
            project_path: project.to_string_lossy().into_owned(),
            package_id: "Gamma".into(),
            version: "1.0.0".into(),
            source_key: "local".into(),
        },
        1,
        &cancel,
        &restore,
        &mut |event| events.push(event.clone()),
    );
    assert_eq!(event.state, NugetMutationState::Failed);
    assert!(!event.file_modified);
    assert!(!event.verified);
    assert_eq!(event.step, NugetMutationStep::ReadConfig);
    assert!(event.summary.to_lowercase().contains("source"));
    assert_eq!(fs::read(&project).unwrap(), before);
    assert_eq!(*restore_calls.lock().unwrap(), 0);

    let event = perform_install(
        &workspace,
        &NugetInstallRequest {
            project_path: project.to_string_lossy().into_owned(),
            package_id: "Gamma".into(),
            version: "   ".into(),
            source_key: "local".into(),
        },
        2,
        &cancel,
        &restore,
        &mut |_| {},
    );
    assert_eq!(event.state, NugetMutationState::Failed);
    assert!(!event.file_modified);

    let outside = root.join("Outside.csproj");
    write(&outside, TWO_PACKAGE_PROJECT);
    let outside_before = fs::read(&outside).unwrap();
    let event = perform_install(
        &workspace,
        &NugetInstallRequest {
            project_path: outside.to_string_lossy().into_owned(),
            package_id: "Gamma".into(),
            version: "1.0.0".into(),
            source_key: "local".into(),
        },
        3,
        &cancel,
        &restore,
        &mut |_| {},
    );
    assert_eq!(event.state, NugetMutationState::Failed);
    assert!(!event.file_modified);
    assert_eq!(fs::read(&outside).unwrap(), outside_before);
    assert_eq!(*restore_calls.lock().unwrap(), 0);
    let _ = fs::remove_dir_all(&root);
}

#[test]
fn update_preview_reports_inline_and_shared_central_declarations() {
    let (root, workspace, _feed) = setup_workspace("update-preview");
    let project = workspace.join("src/Api/Api.csproj");
    let project_xml = r#"<Project Sdk="Microsoft.NET.Sdk">
  <PropertyGroup>
    <TargetFramework>net9.0</TargetFramework>
  </PropertyGroup>
  <ItemGroup>
    <PackageReference Include="Newtonsoft.Json" Version="12.0.3" />
  </ItemGroup>
</Project>
"#;
    write(&project, project_xml);
    let inline = nuget_preview_update(
        project.to_string_lossy().into_owned(),
        Some(workspace.to_string_lossy().into_owned()),
        "newtonsoft.json".into(),
        "13.0.3".into(),
        "local".into(),
    )
    .expect("inline preview");
    assert_eq!(inline.package_id, "Newtonsoft.Json");
    assert_eq!(inline.project_path, canonical(&project));
    assert_eq!(inline.project_name, "Api");
    assert_eq!(inline.current_version, "12.0.3");
    assert_eq!(inline.target_version, "13.0.3");
    assert_eq!(inline.source_key, "local");
    assert_eq!(inline.declaration_file_path, canonical(&project));
    assert_eq!(inline.declaration_file_name, "Api.csproj");
    assert_eq!(
        inline.declaration_line,
        Some(line_of(project_xml, "Newtonsoft.Json"))
    );
    assert!(!inline.is_shared_central);
    assert_eq!(inline.affected_project_names, vec!["Api"]);

    // Central package shared by Api and Core.
    let props = workspace.join("Directory.Packages.props");
    let props_xml = r#"<Project>
  <PropertyGroup>
    <ManagePackageVersionsCentrally>true</ManagePackageVersionsCentrally>
  </PropertyGroup>
  <ItemGroup>
    <PackageVersion Include="Newtonsoft.Json" Version="12.0.3" />
  </ItemGroup>
</Project>
"#;
    write(&props, props_xml);
    let central_project_xml = r#"<Project Sdk="Microsoft.NET.Sdk">
  <PropertyGroup>
    <TargetFramework>net9.0</TargetFramework>
  </PropertyGroup>
  <ItemGroup>
    <PackageReference Include="Newtonsoft.Json" />
  </ItemGroup>
</Project>
"#;
    write(&project, central_project_xml);
    write(&workspace.join("src/Core/Core.csproj"), central_project_xml);

    let central = nuget_preview_update(
        project.to_string_lossy().into_owned(),
        Some(workspace.to_string_lossy().into_owned()),
        "Newtonsoft.Json".into(),
        "13.0.3".into(),
        "local".into(),
    )
    .expect("central preview");
    assert_eq!(central.current_version, "12.0.3");
    assert_eq!(central.declaration_file_path, canonical(&props));
    assert_eq!(central.declaration_file_name, "Directory.Packages.props");
    assert_eq!(
        central.declaration_line,
        Some(line_of(props_xml, "Newtonsoft.Json"))
    );
    assert!(central.is_shared_central);
    assert_eq!(
        central.affected_project_names,
        vec!["Api".to_string(), "Core".to_string()]
    );

    // Missing package and missing workspace preview return None.
    assert!(
        nuget_preview_update(
            project.to_string_lossy().into_owned(),
            Some(workspace.to_string_lossy().into_owned()),
            "Absent".into(),
            "1.0.0".into(),
            "local".into(),
        )
        .is_none()
    );
    let _ = fs::remove_dir_all(&root);
}

#[test]
fn update_edits_only_target_package_inline_and_verifies_restore() {
    let (root, workspace, _feed) = setup_workspace("update-inline");
    let project = workspace.join("src/App/App.csproj");
    let sibling = workspace.join("src/Other/Other.csproj");
    write(&project, TWO_PACKAGE_PROJECT);
    write(&sibling, TWO_PACKAGE_PROJECT);
    let sibling_before = fs::read(&sibling).unwrap();
    let restore = |_: &Path, _: &Path, _: &AtomicBool| RestoreOutcome::Succeeded;
    let request = NugetUpdateRequest {
        project_path: project.to_string_lossy().into_owned(),
        package_id: "Alpha".into(),
        current_version: "1.0.0".into(),
        target_version: "3.0.0".into(),
        source_key: "local".into(),
    };
    let (events, final_event) = collect_update(&workspace, &request, &restore);
    assert_eq!(final_event.kind, NugetMutationKind::Update);
    assert_eq!(final_event.state, NugetMutationState::Succeeded);
    assert_eq!(final_event.step, NugetMutationStep::Done);
    assert_eq!(final_event.prior_version.as_deref(), Some("1.0.0"));
    assert_eq!(final_event.target_version.as_deref(), Some("3.0.0"));
    assert_eq!(final_event.declaration_file_name.as_deref(), Some("App.csproj"));
    assert!(final_event.file_modified);
    assert!(final_event.verified);
    assert_eq!(events.last(), Some(&final_event));
    let updated = fs::read_to_string(&project).unwrap();
    assert!(updated.contains(r#"<PackageReference Include="Alpha" Version="3.0.0" />"#));
    assert!(updated.contains(r#"<PackageReference Include="Beta" Version="2.0.0" />"#));
    assert_eq!(fs::read(&sibling).unwrap(), sibling_before);

    // Missing package fails in ReadConfig without touching files or restore.
    let before = fs::read(&project).unwrap();
    let restore_calls = Arc::new(Mutex::new(0usize));
    let calls = Arc::clone(&restore_calls);
    let counting_restore = move |_: &Path, _: &Path, _: &AtomicBool| {
        *calls.lock().unwrap_or_else(|p| p.into_inner()) += 1;
        RestoreOutcome::Succeeded
    };
    let missing = perform_update(
        &workspace,
        &NugetUpdateRequest {
            project_path: project.to_string_lossy().into_owned(),
            package_id: "Absent".into(),
            current_version: "1.0.0".into(),
            target_version: "2.0.0".into(),
            source_key: "local".into(),
        },
        10,
        &AtomicBool::new(false),
        &counting_restore,
        &mut |_| {},
    );
    assert_eq!(missing.state, NugetMutationState::Failed);
    assert!(!missing.file_modified);
    assert_eq!(fs::read(&project).unwrap(), before);
    assert_eq!(*restore_calls.lock().unwrap(), 0);
    let _ = fs::remove_dir_all(&root);
}

#[test]
fn update_edits_shared_central_package_version_and_central_override() {
    let (root, workspace, _feed) = setup_workspace("update-central");
    let props = workspace.join("Directory.Packages.props");
    let props_xml = r#"<Project>
  <PropertyGroup>
    <ManagePackageVersionsCentrally>true</ManagePackageVersionsCentrally>
  </PropertyGroup>
  <ItemGroup>
    <PackageVersion Include="Newtonsoft.Json" Version="12.0.3" />
    <PackageVersion Include="Serilog" Version="3.1.1" />
    <PackageVersion Include="Dapper" Version="2.0.0" />
  </ItemGroup>
</Project>
"#;
    write(&props, props_xml);
    let project = workspace.join("src/Api/Api.csproj");
    let project_xml = r#"<Project Sdk="Microsoft.NET.Sdk">
  <PropertyGroup>
    <TargetFramework>net9.0</TargetFramework>
  </PropertyGroup>
  <ItemGroup>
    <PackageReference Include="Newtonsoft.Json" />
    <PackageReference Include="Serilog" />
    <PackageReference Include="Dapper" VersionOverride="2.1.0" />
  </ItemGroup>
</Project>
"#;
    write(&project, project_xml);
    let sibling = workspace.join("src/Core/Core.csproj");
    write(&sibling, project_xml);
    let project_before = fs::read(&project).unwrap();
    let sibling_before = fs::read(&sibling).unwrap();

    let request = NugetUpdateRequest {
        project_path: project.to_string_lossy().into_owned(),
        package_id: "Newtonsoft.Json".into(),
        current_version: "12.0.3".into(),
        target_version: "13.0.3".into(),
        source_key: "local".into(),
    };
    let (_, central_event) = collect_update(&workspace, &request, &restore_ok);
    assert_eq!(central_event.state, NugetMutationState::Succeeded);
    assert_eq!(
        central_event.declaration_file_name.as_deref(),
        Some("Directory.Packages.props")
    );
    assert!(central_event.file_modified);
    assert!(central_event.verified);
    let props_after = fs::read_to_string(&props).unwrap();
    assert!(props_after.contains(r#"<PackageVersion Include="Newtonsoft.Json" Version="13.0.3" />"#));
    assert!(props_after.contains(r#"<PackageVersion Include="Serilog" Version="3.1.1" />"#));
    assert!(props_after.contains(r#"<PackageVersion Include="Dapper" Version="2.0.0" />"#));
    assert_eq!(fs::read(&project).unwrap(), project_before);
    assert_eq!(fs::read(&sibling).unwrap(), sibling_before);

    // Central override edits VersionOverride, not the central PackageVersion.
    let override_request = NugetUpdateRequest {
        project_path: project.to_string_lossy().into_owned(),
        package_id: "Dapper".into(),
        current_version: "2.1.0".into(),
        target_version: "2.2.0".into(),
        source_key: "local".into(),
    };
    let (_, override_event) = collect_update(&workspace, &override_request, &restore_ok);
    assert_eq!(override_event.state, NugetMutationState::Succeeded);
    let project_after = fs::read_to_string(&project).unwrap();
    assert!(project_after.contains(r#"<PackageReference Include="Dapper" VersionOverride="2.2.0" />"#));
    assert!(!project_after.contains(r#"VersionOverride="2.1.0""#));
    let props_after = fs::read_to_string(&props).unwrap();
    assert!(props_after.contains(r#"<PackageVersion Include="Dapper" Version="2.0.0" />"#));
    assert_eq!(fs::read(&sibling).unwrap(), sibling_before);
    let _ = fs::remove_dir_all(&root);
}

#[test]
fn update_restore_failure_after_write_reports_modified_unverified_and_cancel_reports_cancelled() {
    let (root, workspace, _feed) = setup_workspace("update-fail");
    let project = workspace.join("src/App/App.csproj");
    write(&project, TWO_PACKAGE_PROJECT);
    let failing = |_: &Path, _: &Path, _: &AtomicBool| RestoreOutcome::Failed {
        summary: "Restore failed (exit code 1).".into(),
        detail: Some("error NU1301 https://user:pass@feed.test/v3?token=secret".into()),
    };
    let request = NugetUpdateRequest {
        project_path: project.to_string_lossy().into_owned(),
        package_id: "Alpha".into(),
        current_version: "1.0.0".into(),
        target_version: "2.0.0".into(),
        source_key: "local".into(),
    };
    let (_, final_event) = collect_update(&workspace, &request, &failing);
    assert_eq!(final_event.state, NugetMutationState::Failed);
    assert_eq!(final_event.step, NugetMutationStep::RestoreVerify);
    assert!(!final_event.verified);
    assert!(final_event.file_modified);
    let detail = final_event.detail.clone().unwrap_or_default();
    assert!(!detail.contains("secret"));
    assert!(!detail.contains("user:pass"));
    assert!(!final_event.summary.contains("secret"));
    // The written target version stays on disk until the caller refreshes.
    assert!(fs::read_to_string(&project)
        .unwrap()
        .contains(r#"<PackageReference Include="Alpha" Version="2.0.0" />"#));

    let cancel = AtomicBool::new(false);
    let cancelling = |_: &Path, _: &Path, cancel: &AtomicBool| {
        cancel.store(true, Ordering::SeqCst);
        RestoreOutcome::Cancelled
    };
    let mut events = Vec::new();
    let cancelled = perform_update(
        &workspace,
        &NugetUpdateRequest {
            project_path: project.to_string_lossy().into_owned(),
            package_id: "Beta".into(),
            current_version: "2.0.0".into(),
            target_version: "3.0.0".into(),
            source_key: "local".into(),
        },
        11,
        &cancel,
        &cancelling,
        &mut |event| events.push(event.clone()),
    );
    assert_eq!(cancelled.state, NugetMutationState::Cancelled);
    assert!(!cancelled.verified);
    assert!(cancelled.file_modified);
    assert_eq!(events.last(), Some(&cancelled));
    assert!(fs::read_to_string(&project)
        .unwrap()
        .contains(r#"<PackageReference Include="Beta" Version="3.0.0" />"#));
    let _ = fs::remove_dir_all(&root);
}

#[test]
fn remove_deletes_only_chosen_reference_and_prunes_empty_item_group() {
    let (root, workspace, _feed) = setup_workspace("remove-direct");
    let project = workspace.join("src/App/App.csproj");
    let sibling = workspace.join("src/Other/Other.csproj");
    let xml = r#"<Project Sdk="Microsoft.NET.Sdk">
  <PropertyGroup>
    <TargetFramework>net9.0</TargetFramework>
  </PropertyGroup>
  <ItemGroup>
    <PackageReference Include="Alpha" Version="1.0.0" />
    <PackageReference Include="Beta" Version="2.0.0" />
  </ItemGroup>
  <ItemGroup>
    <PackageReference Include="Solo" Version="5.0.0" />
  </ItemGroup>
</Project>
"#;
    write(&project, xml);
    write(&sibling, xml);
    let sibling_before = fs::read(&sibling).unwrap();
    let restore = |_: &Path, _: &Path, _: &AtomicBool| RestoreOutcome::Succeeded;
    let request = NugetRemoveRequest {
        project_path: project.to_string_lossy().into_owned(),
        package_id: "Solo".into(),
    };
    let (events, final_event) = collect_remove(&workspace, &request, &restore);
    assert_eq!(final_event.kind, NugetMutationKind::Remove);
    assert_eq!(final_event.state, NugetMutationState::Succeeded);
    assert_eq!(final_event.step, NugetMutationStep::Done);
    assert_eq!(final_event.prior_version.as_deref(), Some("5.0.0"));
    assert_eq!(final_event.declaration_file_name.as_deref(), Some("App.csproj"));
    assert!(final_event.file_modified);
    assert!(final_event.verified);
    assert!(!final_event.remained_transitive);
    assert_eq!(events.last(), Some(&final_event));
    let updated = fs::read_to_string(&project).unwrap();
    assert!(!updated.contains("Include=\"Solo\""));
    assert!(updated.contains(r#"<PackageReference Include="Alpha" Version="1.0.0" />"#));
    assert!(updated.contains(r#"<PackageReference Include="Beta" Version="2.0.0" />"#));
    assert_eq!(
        updated.matches("<ItemGroup>").count(),
        1,
        "empty ItemGroup should be pruned safely"
    );
    assert_eq!(fs::read(&sibling).unwrap(), sibling_before);

    let second = perform_remove(
        &workspace,
        &NugetRemoveRequest {
            project_path: project.to_string_lossy().into_owned(),
            package_id: "Alpha".into(),
        },
        12,
        &AtomicBool::new(false),
        &restore,
        &mut |_| {},
    );
    assert_eq!(second.state, NugetMutationState::Succeeded);
    assert!(second.prior_version.as_deref() == Some("1.0.0"));
    let updated = fs::read_to_string(&project).unwrap();
    assert!(!updated.contains("Include=\"Alpha\""));
    assert!(updated.contains("Include=\"Beta\""));
    assert_eq!(fs::read(&sibling).unwrap(), sibling_before);
    let _ = fs::remove_dir_all(&root);
}

#[test]
fn remove_transitive_only_dependency_is_rejected_without_touching_files() {
    let (root, workspace, _feed) = setup_workspace("remove-transitive-reject");
    let project = workspace.join("src/App/App.csproj");
    write(
        &project,
        r#"<Project Sdk="Microsoft.NET.Sdk">
  <PropertyGroup><TargetFramework>net9.0</TargetFramework></PropertyGroup>
  <ItemGroup>
    <PackageReference Include="Alpha" Version="1.0.0" />
  </ItemGroup>
</Project>
"#,
    );
    let project_dir = project.parent().unwrap();
    write(
        &project_dir.join("obj/project.assets.json"),
        r#"{
  "version": 3,
  "targets": {
    "net9.0": {
      "Alpha/1.0.0": {"type": "package", "dependencies": {"Hidden.Transitive": "2.0.0"}},
      "Hidden.Transitive/2.0.0": {"type": "package"}
    }
  },
  "libraries": {
    "Alpha/1.0.0": {"type": "package"},
    "Hidden.Transitive/2.0.0": {"type": "package"}
  }
}"#,
    );
    let before = fs::read(&project).unwrap();
    let restore_calls = Arc::new(Mutex::new(0usize));
    let calls = Arc::clone(&restore_calls);
    let restore = move |_: &Path, _: &Path, _: &AtomicBool| {
        *calls.lock().unwrap_or_else(|p| p.into_inner()) += 1;
        RestoreOutcome::Succeeded
    };
    let (_, final_event) = collect_remove(
        &workspace,
        &NugetRemoveRequest {
            project_path: project.to_string_lossy().into_owned(),
            package_id: "Hidden.Transitive".into(),
        },
        &restore,
    );
    assert_eq!(final_event.state, NugetMutationState::Failed);
    assert_eq!(final_event.step, NugetMutationStep::ReadConfig);
    assert!(!final_event.file_modified);
    assert!(!final_event.verified);
    assert_eq!(final_event.summary, "Direct removal unavailable");
    let detail = final_event.detail.unwrap_or_default();
    assert!(detail.lowercase_contains("not an editable direct"));
    assert_eq!(fs::read(&project).unwrap(), before);
    assert_eq!(*restore_calls.lock().unwrap(), 0);

    let absent = perform_remove(
        &workspace,
        &NugetRemoveRequest {
            project_path: project.to_string_lossy().into_owned(),
            package_id: "Absent".into(),
        },
        13,
        &AtomicBool::new(false),
        &restore,
        &mut |_| {},
    );
    assert_eq!(absent.state, NugetMutationState::Failed);
    assert_eq!(absent.summary, "Direct removal unavailable");
    assert!(!absent.file_modified);
    assert_eq!(fs::read(&project).unwrap(), before);
    assert_eq!(*restore_calls.lock().unwrap(), 0);
    let _ = fs::remove_dir_all(&root);
}

trait LowercaseContains {
    fn lowercase_contains(&self, needle: &str) -> bool;
}

impl LowercaseContains for String {
    fn lowercase_contains(&self, needle: &str) -> bool {
        self.to_lowercase().contains(needle)
    }
}

#[test]
fn remove_reports_remaining_transitive_chain_after_restore() {
    let (root, workspace, _feed) = setup_workspace("remove-remains-transitive");
    let project = workspace.join("src/App/App.csproj");
    write(
        &project,
        r#"<Project Sdk="Microsoft.NET.Sdk">
  <PropertyGroup><TargetFramework>net9.0</TargetFramework></PropertyGroup>
  <ItemGroup>
    <PackageReference Include="Serilog" Version="4.2.0" />
    <PackageReference Include="Serilog.Sinks.Console" Version="6.0.0" />
  </ItemGroup>
</Project>
"#,
    );
    write(
        &project.parent().unwrap().join("obj/project.assets.json"),
        r#"{
  "version": 3,
  "targets": {
    "net9.0": {
      "Serilog.Sinks.Console/6.0.0": {
        "type": "package",
        "dependencies": {"Serilog": "4.2.0"}
      },
      "Serilog/4.2.0": {"type": "package"}
    }
  },
  "libraries": {
    "Serilog.Sinks.Console/6.0.0": {"type": "package"},
    "Serilog/4.2.0": {"type": "package"}
  }
}"#,
    );
    let restore = |_: &Path, _: &Path, _: &AtomicBool| RestoreOutcome::Succeeded;
    let (_, final_event) = collect_remove(
        &workspace,
        &NugetRemoveRequest {
            project_path: project.to_string_lossy().into_owned(),
            package_id: "Serilog".into(),
        },
        &restore,
    );
    assert_eq!(final_event.state, NugetMutationState::Succeeded);
    assert!(final_event.file_modified);
    assert!(final_event.verified);
    assert!(final_event.remained_transitive);
    assert_eq!(
        final_event.remaining_transitive_required_by.as_deref(),
        Some("Serilog.Sinks.Console 6.0.0")
    );
    assert_eq!(
        final_event.remaining_transitive_chain,
        vec![
            "App".to_string(),
            "Serilog.Sinks.Console 6.0.0".to_string(),
            "Serilog 4.2.0".to_string()
        ]
    );
    let updated = fs::read_to_string(&project).unwrap();
    assert!(!updated.contains("Include=\"Serilog\""));
    assert!(updated.contains("Include=\"Serilog.Sinks.Console\""));
    let _ = fs::remove_dir_all(&root);
}

#[test]
fn workspace_tools_event_bus_integration_and_untrusted_rejection() {
    let (root, workspace, feed) = setup_workspace("tools-integration");
    write(&feed.join("Alpha.1.0.0.nupkg"), b"pkg");
    let project = workspace.join("src/App/App.csproj");
    write(&project, TWO_PACKAGE_PROJECT);
    let storage = temp_dir("tools-integration-storage");
    let tools = WorkspaceTools::new(
        workspace.to_string_lossy().into_owned(),
        storage.to_string_lossy().into_owned(),
    );
    assert!(tools.grant());
    let workspace_string = canonical(&workspace);

    let (sender, receiver) = mpsc::channel();
    let subscription = mink_runtime::events::subscribe(move |event| {
        let _ = sender.send(event.clone());
    });
    let wait = |predicate: &mut dyn FnMut(&Event) -> bool| {
        let deadline = Instant::now() + Duration::from_secs(5);
        loop {
            let remaining = deadline.saturating_duration_since(Instant::now());
            match receiver.recv_timeout(remaining) {
                Ok(event) if predicate(&event) => return event,
                Ok(_) => {}
                Err(_) => panic!("timed out waiting for workspace event"),
            }
        }
    };

    // #102 search event via WorkspaceTools.
    let search_id = tools.nuget_start_search("local".into(), "Alpha".into(), false);
    let search_terminal = wait(&mut |event| {
        matches!(
            event,
            Event::NugetSearchUpdated(update)
                if update.workspace_path == workspace_string
                    && update.request_id == search_id
                    && update.outcome == mink_runtime::events::NugetSearchOutcome::Results
        )
    });
    let Event::NugetSearchUpdated(search) = search_terminal else {
        unreachable!()
    };
    assert_eq!(search.packages.len(), 1);
    assert_eq!(search.packages[0].package_id, "Alpha");

    // #104 update check event via WorkspaceTools.
    let check_id = tools.nuget_start_check_updates(
        project.to_string_lossy().into_owned(),
        false,
        Some("local".into()),
    );
    let check_terminal = wait(&mut |event| {
        matches!(
            event,
            Event::NugetUpdateCheckUpdated(update)
                if update.workspace_path == workspace_string
                    && update.request_id == check_id
                    && update.state == NugetUpdateCheckState::Completed
        )
    });
    let Event::NugetUpdateCheckUpdated(check) = check_terminal else {
        unreachable!()
    };
    assert_eq!(check.confirmed_feed_names, vec!["local"]);

    // #106 rejection event via WorkspaceTools (no restore process required).
    let remove_id = tools.nuget_start_remove(NugetRemoveRequest {
        project_path: project.to_string_lossy().into_owned(),
        package_id: "Absent".into(),
    });
    let remove_terminal = wait(&mut |event| {
        matches!(
            event,
            Event::NugetMutationUpdated(update)
                if update.workspace_path == workspace_string
                    && update.operation_id == remove_id
                    && update.state == NugetMutationState::Failed
        )
    });
    let Event::NugetMutationUpdated(remove) = remove_terminal else {
        unreachable!()
    };
    assert_eq!(remove.kind, NugetMutationKind::Remove);
    assert_eq!(remove.summary, "Direct removal unavailable");

    // Preview and offline methods on WorkspaceTools.
    let preview = tools
        .nuget_preview_update(
            project.to_string_lossy().into_owned(),
            "Alpha".into(),
            "2.0.0".into(),
            "local".into(),
        )
        .expect("preview via WorkspaceTools");
    assert_eq!(preview.current_version, "1.0.0");
    assert_eq!(preview.target_version, "2.0.0");
    assert_eq!(
        tools
            .nuget_inspect_references(project.to_string_lossy().into_owned())
            .direct_references
            .iter()
            .find(|reference| reference.package_id == "Alpha")
            .map(|reference| reference.provenance.clone()),
        Some(NugetVersionProvenance::Inline)
    );
    assert!(
        tools
            .nuget_list_sources()
            .sources
            .iter()
            .any(|source| source.key == "local")
    );

    // Untrusted workspace rejects all operations without writing files or running restore.
    let untrusted_storage = temp_dir("untrusted-storage");
    let untrusted = WorkspaceTools::new(
        workspace.to_string_lossy().into_owned(),
        untrusted_storage.to_string_lossy().into_owned(),
    );
    assert!(!untrusted.is_trusted());
    let before = fs::read(&project).unwrap();
    let untrusted_search_id = untrusted.nuget_start_search("local".into(), "Alpha".into(), false);
    let untrusted_search = wait(&mut |event| {
        matches!(
            event,
            Event::NugetSearchUpdated(update)
                if update.workspace_path == workspace_string
                    && update.request_id == untrusted_search_id
        )
    });
    let Event::NugetSearchUpdated(search) = untrusted_search else {
        unreachable!()
    };
    assert!(search
        .message
        .unwrap_or_default()
        .to_lowercase()
        .contains("trust"));

    let untrusted_update_id = untrusted.nuget_start_check_updates(
        project.to_string_lossy().into_owned(),
        false,
        None,
    );
    let untrusted_update = wait(&mut |event| {
        matches!(
            event,
            Event::NugetUpdateCheckUpdated(update)
                if update.workspace_path == workspace_string
                    && update.request_id == untrusted_update_id
        )
    });
    let Event::NugetUpdateCheckUpdated(update) = untrusted_update else {
        unreachable!()
    };
    assert_eq!(update.state, NugetUpdateCheckState::Failed);
    assert!(update
        .message
        .unwrap_or_default()
        .to_lowercase()
        .contains("trust"));

    let untrusted_install_id = untrusted.nuget_start_install(NugetInstallRequest {
        project_path: project.to_string_lossy().into_owned(),
        package_id: "Gamma".into(),
        version: "1.0.0".into(),
        source_key: "local".into(),
    });
    let untrusted_install = wait(&mut |event| {
        matches!(
            event,
            Event::NugetMutationUpdated(mutation)
                if mutation.workspace_path == workspace_string
                    && mutation.operation_id == untrusted_install_id
        )
    });
    let Event::NugetMutationUpdated(install) = untrusted_install else {
        unreachable!()
    };
    assert_eq!(install.kind, NugetMutationKind::Install);
    assert_eq!(install.state, NugetMutationState::Failed);
    assert!(!install.file_modified);
    assert!(format!(
        "{} {}",
        install.summary,
        install.detail.unwrap_or_default()
    )
    .to_lowercase()
    .contains("trust"));

    let untrusted_update_mutation_id = untrusted.nuget_start_update(NugetUpdateRequest {
        project_path: project.to_string_lossy().into_owned(),
        package_id: "Alpha".into(),
        current_version: "1.0.0".into(),
        target_version: "2.0.0".into(),
        source_key: "local".into(),
    });
    let untrusted_update_mutation = wait(&mut |event| {
        matches!(
            event,
            Event::NugetMutationUpdated(mutation)
                if mutation.workspace_path == workspace_string
                    && mutation.operation_id == untrusted_update_mutation_id
        )
    });
    let Event::NugetMutationUpdated(update_mutation) = untrusted_update_mutation else {
        unreachable!()
    };
    assert_eq!(update_mutation.state, NugetMutationState::Failed);
    assert!(!update_mutation.file_modified);

    let untrusted_remove_id = untrusted.nuget_start_remove(NugetRemoveRequest {
        project_path: project.to_string_lossy().into_owned(),
        package_id: "Alpha".into(),
    });
    let untrusted_remove = wait(&mut |event| {
        matches!(
            event,
            Event::NugetMutationUpdated(mutation)
                if mutation.workspace_path == workspace_string
                    && mutation.operation_id == untrusted_remove_id
        )
    });
    let Event::NugetMutationUpdated(remove_mutation) = untrusted_remove else {
        unreachable!()
    };
    assert_eq!(remove_mutation.state, NugetMutationState::Failed);
    assert!(!remove_mutation.file_modified);
    assert_eq!(fs::read(&project).unwrap(), before);

    assert!(mink_runtime::events::unsubscribe(subscription));
    let _ = fs::remove_dir_all(&root);
    let _ = fs::remove_dir_all(&storage);
    let _ = fs::remove_dir_all(&untrusted_storage);
}

#[test]
fn production_restore_runner_uses_dotnet_and_sanitizes_failure() {
    let root = temp_dir("restore-prod");
    let bin = root.join("bin");
    fs::create_dir_all(&bin).unwrap();
    let marker = root.join("restore-argv");
    let script = bin.join("dotnet");
    write(
        &script,
        format!(
            "#!/bin/sh\nif [ \"$1\" = \"--version\" ]; then echo 10.0.402; exit 0; fi\nprintf '%s\\n' \"$*\" > \"{}\"\necho 'Restore failed Password=supersecret' >&2\nexit 1\n",
            marker.display()
        ),
    );
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        fs::set_permissions(&script, fs::Permissions::from_mode(0o755)).unwrap();
    }
    let workspace = root.join("workspace");
    let project = workspace.join("App/App.csproj");
    fs::create_dir_all(project.parent().unwrap()).unwrap();
    write(&project, TWO_PACKAGE_PROJECT);

    // Serialize PATH mutation inside this single test binary; no other test in
    // this binary invokes an external dotnet process.
    let old_path = std::env::var_os("PATH");
    let mut new_path = bin.as_os_str().to_os_string();
    if let Some(old) = &old_path {
        new_path.push(":");
        new_path.push(old);
    }
    unsafe { std::env::set_var("PATH", &new_path) };
    let outcome = mink_runtime::nuget::mutations::run_restore_process(
        &workspace,
        &project,
        &AtomicBool::new(false),
    );
    unsafe {
        match old_path {
            Some(old) => std::env::set_var("PATH", old),
            None => std::env::remove_var("PATH"),
        }
    }
    match outcome {
        RestoreOutcome::Failed { summary, detail } => {
            assert!(!summary.contains("supersecret"));
            let detail = detail.unwrap_or_default();
            assert!(!detail.contains("supersecret"));
            assert!(detail.contains("Restore failed"));
        }
        other => panic!("expected failed restore, got {other:?}"),
    }
    let args = fs::read_to_string(&marker).unwrap_or_default();
    assert!(args.contains("restore"), "dotnet args: {args}");
    assert!(args.contains("App.csproj"), "dotnet args: {args}");
    let _ = fs::remove_dir_all(&root);
}

#[test]
fn restore_failure_formatter_surfaces_nu1301_auth_errors_beyond_noisy_warnings() {
    let mut stdout = String::from("Determining projects to restore...\n");
    for i in 0..40 {
        stdout.push_str(&format!(
            "  Restored /work/src/Project{i}/Project{i}.csproj (in 150 ms).\n"
        ));
    }
    stdout.push_str(
        "/usr/local/share/dotnet/sdk/10.0.402/NuGet.targets(198,5): warning : Your request could not be authenticated by the GitHub Packages service. [/work/test/App.Tests.csproj]\n\
         /work/test/App.Tests.csproj : error NU1301: Failed to retrieve information about 'Acme.Pkg' from remote source 'https://user:secretpass@nuget.pkg.github.com/org/index.json'.\n\
         /work/test/App.Tests.csproj : error NU1301:   Response status code does not indicate success: 403 (Forbidden).\n\
         /work/src/App.Api/App.Api.csproj : error NU1301: Failed to retrieve information about 'Acme.Pkg' from remote source 'https://user:secretpass@nuget.pkg.github.com/org/index.json'. [/work/test/App.Tests.csproj]\n",
    );
    let (summary, detail) =
        mink_runtime::nuget::mutations::format_restore_failure_output("exit code 1", &stdout, "");
    assert_eq!(
        summary,
        "Restore failed: package source authentication rejected (NU1301)."
    );
    let detail = detail.expect("detail should be present");
    assert!(detail.contains("error NU1301: Failed to retrieve information about 'Acme.Pkg'"));
    assert!(detail.contains("403 (Forbidden)"));
    assert!(!detail.contains("secretpass"));
    assert!(!detail.contains("Restored /work/src/Project0"));
    // Deduplicated across project references.
    assert_eq!(
        detail
            .matches("Failed to retrieve information about 'Acme.Pkg'")
            .count(),
        1
    );
}

#[test]
fn batch_update_edits_inline_packages_across_projects_and_restores_each_project_once() {
    let (root, workspace, _feed) = setup_workspace("batch-inline");
    let project_a = workspace.join("src/App/App.csproj");
    let project_b = workspace.join("src/Other/Other.csproj");
    let project_a_xml = TWO_PACKAGE_PROJECT.replace('\n', "\r\n");
    let project_b_xml = r#"<Project Sdk="Microsoft.NET.Sdk">
  <PropertyGroup>
    <TargetFramework>net9.0</TargetFramework>
  </PropertyGroup>
  <ItemGroup>
    <PackageReference Include="Gamma" Version="3.0.0" />
  </ItemGroup>
</Project>
"#;
    write(&project_a, &project_a_xml);
    write(&project_b, project_b_xml);
    let restore_calls = Arc::new(Mutex::new(Vec::new()));
    let calls = Arc::clone(&restore_calls);
    let restore = move |ws: &Path, proj: &Path, _: &AtomicBool| {
        calls
            .lock()
            .unwrap_or_else(|p| p.into_inner())
            .push((ws.to_path_buf(), proj.to_path_buf()));
        RestoreOutcome::Succeeded
    };
    let request = NugetBatchUpdateRequest {
        items: vec![
            NugetUpdateRequest {
                project_path: project_a.to_string_lossy().into_owned(),
                package_id: "Alpha".into(),
                current_version: "1.0.0".into(),
                target_version: "1.1.0".into(),
                source_key: "local".into(),
            },
            NugetUpdateRequest {
                project_path: project_a.to_string_lossy().into_owned(),
                package_id: "Beta".into(),
                current_version: "2.0.0".into(),
                target_version: "2.1.0".into(),
                source_key: "local".into(),
            },
            NugetUpdateRequest {
                project_path: project_b.to_string_lossy().into_owned(),
                package_id: "Gamma".into(),
                current_version: "3.0.0".into(),
                target_version: "3.2.0".into(),
                source_key: "local".into(),
            },
        ],
    };
    let (events, final_event) = collect_batch_update(&workspace, &request, &restore);
    assert_eq!(final_event.kind, NugetMutationKind::Update);
    assert_eq!(final_event.state, NugetMutationState::Succeeded);
    assert_eq!(final_event.step, NugetMutationStep::Done);
    assert_eq!(final_event.operation_id, 12);
    assert_eq!(final_event.package_id, "3 packages");
    assert_eq!(final_event.project_path, canonical(&workspace));
    assert_eq!(final_event.summary, "Updated 3 packages.");
    assert!(final_event.file_modified);
    assert!(final_event.verified);
    assert_eq!(events.last(), Some(&final_event));
    assert!(events.iter().any(|event| {
        event.state == NugetMutationState::Running && event.step == NugetMutationStep::ReadConfig
    }));
    assert!(events.iter().any(|event| {
        event.state == NugetMutationState::Running && event.step == NugetMutationStep::WriteFile
    }));
    assert!(events.iter().any(|event| {
        event.state == NugetMutationState::Running && event.step == NugetMutationStep::RestoreVerify
    }));
    assert!(events
        .iter()
        .all(|event| event.state != NugetMutationState::Succeeded || event == &final_event));

    let updated_a = fs::read_to_string(&project_a).unwrap();
    assert!(updated_a.contains(r#"<PackageReference Include="Alpha" Version="1.1.0" />"#));
    assert!(updated_a.contains(r#"<PackageReference Include="Beta" Version="2.1.0" />"#));
    assert!(updated_a.contains("\r\n"));
    assert!(!updated_a.replace("\r\n", "").contains('\n'));
    let updated_b = fs::read_to_string(&project_b).unwrap();
    assert!(updated_b.contains(r#"<PackageReference Include="Gamma" Version="3.2.0" />"#));

    let restored = restore_calls.lock().unwrap();
    assert_eq!(restored.len(), 2, "restore must run once per unique project");
    let mut actual: Vec<String> = restored.iter().map(|(_, proj)| canonical(proj)).collect();
    actual.sort();
    let mut expected = vec![canonical(&project_a), canonical(&project_b)];
    expected.sort();
    assert_eq!(actual, expected);
    let _ = fs::remove_dir_all(&root);
}

#[test]
fn batch_update_central_packages_dedupes_shared_targets_and_keeps_xml_clean() {
    let (root, workspace, _feed) = setup_workspace("batch-central");
    let props = workspace.join("Directory.Packages.props");
    let props_xml = r#"<Project>
  <PropertyGroup>
    <ManagePackageVersionsCentrally>true</ManagePackageVersionsCentrally>
  </PropertyGroup>
  <ItemGroup>
    <PackageVersion Include="Newtonsoft.Json" Version="12.0.3" />
    <PackageVersion Include="Serilog" Version="3.1.1" />
    <PackageVersion Include="Dapper" Version="2.0.0" />
  </ItemGroup>
</Project>
"#
    .replace('\n', "\r\n");
    write(&props, &props_xml);
    let api = workspace.join("src/Api/Api.csproj");
    let core = workspace.join("src/Core/Core.csproj");
    let api_xml = r#"<Project Sdk="Microsoft.NET.Sdk">
  <PropertyGroup>
    <TargetFramework>net9.0</TargetFramework>
  </PropertyGroup>
  <ItemGroup>
    <PackageReference Include="Newtonsoft.Json" />
    <PackageReference Include="Serilog" />
  </ItemGroup>
</Project>
"#;
    let core_xml = r#"<Project Sdk="Microsoft.NET.Sdk">
  <PropertyGroup>
    <TargetFramework>net9.0</TargetFramework>
  </PropertyGroup>
  <ItemGroup>
    <PackageReference Include="Newtonsoft.Json" />
    <PackageReference Include="Dapper" />
  </ItemGroup>
</Project>
"#;
    write(&api, api_xml);
    write(&core, core_xml);
    let restore_projects = Arc::new(Mutex::new(Vec::new()));
    let calls = Arc::clone(&restore_projects);
    let restore = move |_: &Path, proj: &Path, _: &AtomicBool| {
        calls
            .lock()
            .unwrap_or_else(|p| p.into_inner())
            .push(proj.to_path_buf());
        RestoreOutcome::Succeeded
    };
    let request = NugetBatchUpdateRequest {
        items: vec![
            NugetUpdateRequest {
                project_path: api.to_string_lossy().into_owned(),
                package_id: "Newtonsoft.Json".into(),
                current_version: "12.0.3".into(),
                target_version: "13.0.3".into(),
                source_key: "local".into(),
            },
            NugetUpdateRequest {
                project_path: core.to_string_lossy().into_owned(),
                package_id: "Newtonsoft.Json".into(),
                current_version: "12.0.3".into(),
                target_version: "13.0.3".into(),
                source_key: "local".into(),
            },
            NugetUpdateRequest {
                project_path: api.to_string_lossy().into_owned(),
                package_id: "Serilog".into(),
                current_version: "3.1.1".into(),
                target_version: "4.0.0".into(),
                source_key: "local".into(),
            },
            NugetUpdateRequest {
                project_path: core.to_string_lossy().into_owned(),
                package_id: "Dapper".into(),
                current_version: "2.0.0".into(),
                target_version: "2.1.0".into(),
                source_key: "local".into(),
            },
        ],
    };
    let (_, final_event) = collect_batch_update(&workspace, &request, &restore);
    assert_eq!(final_event.state, NugetMutationState::Succeeded);
    assert_eq!(final_event.summary, "Updated 4 packages.");
    assert_eq!(
        final_event.declaration_file_name.as_deref(),
        Some("Directory.Packages.props")
    );
    assert!(final_event.file_modified);
    assert!(final_event.verified);

    let updated_props = fs::read_to_string(&props).unwrap();
    assert_eq!(
        updated_props
            .matches(r#"<PackageVersion Include="Newtonsoft.Json" Version="13.0.3" />"#)
            .count(),
        1
    );
    assert!(updated_props.contains(r#"<PackageVersion Include="Serilog" Version="4.0.0" />"#));
    assert!(updated_props.contains(r#"<PackageVersion Include="Dapper" Version="2.1.0" />"#));
    assert!(!updated_props.contains("12.0.3"));
    assert!(!updated_props.contains("3.1.1"));
    assert!(!updated_props.contains("2.0.0"));
    assert!(updated_props.contains("\r\n"));
    assert!(!updated_props.replace("\r\n", "").contains('\n'));
    assert_eq!(fs::read_to_string(&api).unwrap(), api_xml);
    assert_eq!(fs::read_to_string(&core).unwrap(), core_xml);

    let restored = restore_projects.lock().unwrap();
    assert_eq!(restored.len(), 2);
    let mut actual: Vec<String> = restored.iter().map(|proj| canonical(proj)).collect();
    actual.sort();
    let mut expected = vec![canonical(&api), canonical(&core)];
    expected.sort();
    assert_eq!(actual, expected);
    let _ = fs::remove_dir_all(&root);
}

#[test]
fn batch_update_single_item_delegates_and_empty_request_fails_without_touching_disk() {
    let (root, workspace, _feed) = setup_workspace("batch-single-empty");
    let project = workspace.join("src/App/App.csproj");
    let xml = TWO_PACKAGE_PROJECT;
    write(&project, xml);
    let before = fs::read(&project).unwrap();

    let empty = NugetBatchUpdateRequest { items: Vec::new() };
    let restore_calls = Arc::new(Mutex::new(0usize));
    let calls = Arc::clone(&restore_calls);
    let restore = move |_: &Path, _: &Path, _: &AtomicBool| {
        *calls.lock().unwrap_or_else(|p| p.into_inner()) += 1;
        RestoreOutcome::Succeeded
    };
    let (_, empty_event) = collect_batch_update(&workspace, &empty, &restore);
    assert_eq!(empty_event.kind, NugetMutationKind::Update);
    assert_eq!(empty_event.state, NugetMutationState::Failed);
    assert_eq!(empty_event.summary, "No packages selected to update.");
    assert!(!empty_event.file_modified);
    assert!(!empty_event.verified);
    assert_eq!(fs::read(&project).unwrap(), before);
    assert_eq!(*restore_calls.lock().unwrap(), 0);

    let single = NugetBatchUpdateRequest {
        items: vec![NugetUpdateRequest {
            project_path: project.to_string_lossy().into_owned(),
            package_id: "Alpha".into(),
            current_version: "1.0.0".into(),
            target_version: "3.0.0".into(),
            source_key: "local".into(),
        }],
    };
    let (_, single_event) = collect_batch_update(&workspace, &single, &restore);
    assert_eq!(single_event.state, NugetMutationState::Succeeded);
    assert_eq!(single_event.package_id, "Alpha");
    assert_eq!(single_event.project_path, canonical(&project));
    assert_eq!(single_event.summary, "Updated Alpha to 3.0.0.");
    assert_eq!(
        single_event.declaration_file_name.as_deref(),
        Some("App.csproj")
    );
    assert_eq!(*restore_calls.lock().unwrap(), 1);
    assert!(fs::read_to_string(&project)
        .unwrap()
        .contains(r#"<PackageReference Include="Alpha" Version="3.0.0" />"#));
    let _ = fs::remove_dir_all(&root);
}

#[test]
fn batch_update_restore_failure_reports_modified_unverified_and_sanitizes_details() {
    let (root, workspace, _feed) = setup_workspace("batch-fail");
    let api = workspace.join("src/Api/Api.csproj");
    let core = workspace.join("src/Core/Core.csproj");
    write(&api, TWO_PACKAGE_PROJECT);
    write(&core, TWO_PACKAGE_PROJECT);
    let restore_calls = Arc::new(Mutex::new(0usize));
    let calls = Arc::clone(&restore_calls);
    let failing = move |_: &Path, _: &Path, _: &AtomicBool| {
        *calls.lock().unwrap_or_else(|p| p.into_inner()) += 1;
        RestoreOutcome::Failed {
            summary: "Restore failed (exit code 1).".into(),
            detail: Some(
                "error NU1301 https://user:pass@feed.test/v3?token=secret".into(),
            ),
        }
    };
    let request = NugetBatchUpdateRequest {
        items: vec![
            NugetUpdateRequest {
                project_path: api.to_string_lossy().into_owned(),
                package_id: "Alpha".into(),
                current_version: "1.0.0".into(),
                target_version: "2.0.0".into(),
                source_key: "local".into(),
            },
            NugetUpdateRequest {
                project_path: core.to_string_lossy().into_owned(),
                package_id: "Alpha".into(),
                current_version: "1.0.0".into(),
                target_version: "2.0.0".into(),
                source_key: "local".into(),
            },
        ],
    };
    let (events, final_event) = collect_batch_update(&workspace, &request, &failing);
    assert_eq!(final_event.state, NugetMutationState::Failed);
    assert_eq!(final_event.step, NugetMutationStep::RestoreVerify);
    assert!(final_event.file_modified);
    assert!(!final_event.verified);
    let detail = final_event.detail.clone().unwrap_or_default();
    assert!(!detail.contains("secret"));
    assert!(!detail.contains("user:pass"));
    assert!(!final_event.summary.contains("secret"));
    assert!(events
        .iter()
        .all(|event| event.state != NugetMutationState::Succeeded));
    assert_eq!(*restore_calls.lock().unwrap(), 1, "stop at first failed restore");
    // Both declaration files were written before restore ran.
    assert!(fs::read_to_string(&api)
        .unwrap()
        .contains(r#"<PackageReference Include="Alpha" Version="2.0.0" />"#));
    assert!(fs::read_to_string(&core)
        .unwrap()
        .contains(r#"<PackageReference Include="Alpha" Version="2.0.0" />"#));
    let _ = fs::remove_dir_all(&root);
}

#[test]
fn batch_update_untrusted_workspace_rejects_without_touching_disk() {
    let (root, workspace, _feed) = setup_workspace("batch-untrusted");
    let project = workspace.join("src/App/App.csproj");
    write(&project, TWO_PACKAGE_PROJECT);
    let storage = temp_dir("batch-untrusted-storage");
    let untrusted = WorkspaceTools::new(
        workspace.to_string_lossy().into_owned(),
        storage.to_string_lossy().into_owned(),
    );
    assert!(!untrusted.is_trusted());
    let before = fs::read(&project).unwrap();
    let workspace_string = canonical(&workspace);
    let (sender, receiver) = mpsc::channel();
    let subscription = mink_runtime::events::subscribe(move |event| {
        let _ = sender.send(event.clone());
    });
    let request_id = untrusted.nuget_start_batch_update(NugetBatchUpdateRequest {
        items: vec![
            NugetUpdateRequest {
                project_path: project.to_string_lossy().into_owned(),
                package_id: "Alpha".into(),
                current_version: "1.0.0".into(),
                target_version: "2.0.0".into(),
                source_key: "local".into(),
            },
            NugetUpdateRequest {
                project_path: project.to_string_lossy().into_owned(),
                package_id: "Beta".into(),
                current_version: "2.0.0".into(),
                target_version: "3.0.0".into(),
                source_key: "local".into(),
            },
        ],
    });
    let deadline = Instant::now() + Duration::from_secs(5);
    let event = loop {
        let remaining = deadline.saturating_duration_since(Instant::now());
        match receiver.recv_timeout(remaining) {
            Ok(Event::NugetMutationUpdated(mutation))
                if mutation.workspace_path == workspace_string
                    && mutation.operation_id == request_id =>
            {
                break mutation;
            }
            Ok(_) => {}
            Err(_) => panic!("timed out waiting for untrusted batch rejection"),
        }
    };
    assert_eq!(event.kind, NugetMutationKind::Update);
    assert_eq!(event.state, NugetMutationState::Failed);
    assert!(!event.file_modified);
    assert!(!event.verified);
    assert!(format!(
        "{} {}",
        event.summary,
        event.detail.unwrap_or_default()
    )
    .to_lowercase()
    .contains("trust"));
    assert_eq!(fs::read(&project).unwrap(), before);
    assert!(mink_runtime::events::unsubscribe(subscription));
    let _ = fs::remove_dir_all(&root);
    let _ = fs::remove_dir_all(&storage);
}
