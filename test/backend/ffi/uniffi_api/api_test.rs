use mink_git::{git_branch_is_valid, git_commit_summary};
use mink_lsp::{
    check_spelling, companion_source_name, companion_tool_available, lsp_server_command,
    validate_companion_document,
};
use mink_plugins::{
    CompanionProviderState, builtin_plugin_count, companion_binary_available,
    companion_binary_available_in, companion_capabilities, companion_provider_status,
};
use mink_runtime::dotnet::targets::{DotnetConfiguration, DotnetTargetKind};
use mink_runtime::dotnet::unsaved::DirtyDocumentInput;
use mink_runtime::dotnet::{
    dotnet_discover_targets, dotnet_inspect_launch_profiles, dotnet_parse_build_diagnostic,
    dotnet_resolve_unsaved_inputs, dotnet_select_target,
};
use mink_runtime::runtime_init;

#[test]
fn uni_ffi_api_covers_every_domain() {
    assert!(runtime_init().contains("\"status\":\"ready\""));

    assert!(git_branch_is_valid("main".to_string()));
    assert!(!git_branch_is_valid("bad branch".to_string()));

    assert_eq!(
        git_commit_summary("abc1234def".to_string(), "  Initial commit ".to_string()),
        "abc1234 Initial commit"
    );

    assert_eq!(
        lsp_server_command("typescript".to_string()).as_deref(),
        Some("tsgo")
    );
    assert_eq!(
        lsp_server_command("sql".to_string()).as_deref(),
        Some("postgres-language-server")
    );
    assert_eq!(lsp_server_command("cobol".to_string()), None);

    assert_eq!(builtin_plugin_count(), 4);
}

#[test]
fn uni_ffi_api_exposes_tsgo_sql_and_bundled_tool_probes() {
    static NEXT: std::sync::atomic::AtomicUsize = std::sync::atomic::AtomicUsize::new(0);
    let root = std::env::temp_dir().join(format!(
        "mink-ffi-tools-{}-{}",
        std::process::id(),
        NEXT.fetch_add(1, std::sync::atomic::Ordering::Relaxed)
    ));
    let _ = std::fs::remove_dir_all(&root);
    let empty = root.join("empty");
    std::fs::create_dir_all(&empty).unwrap();
    let tsgo = root.join("tsgo");
    std::fs::create_dir_all(tsgo.join("tsgo")).unwrap();
    std::fs::write(tsgo.join("tsgo/tsgo"), b"#!/bin/sh\n").unwrap();
    let sqls = root.join("sqls");
    std::fs::create_dir_all(sqls.join("sqls")).unwrap();
    std::fs::write(sqls.join("sqls/sqls"), b"#!/bin/sh\n").unwrap();

    // With an empty tools directory, availability reflects only host fallbacks
    // (`~/.mink/tools` or `PATH`), which may have provisioned `tsgo`.
    let host_has_tsgo = mink_lsp::engine::ToolResolver::new().available("tsgo", "tsgo", None);
    assert_eq!(
        companion_tool_available(
            "typescript".to_owned(),
            None,
            Some(empty.to_string_lossy().into_owned())
        ),
        host_has_tsgo
    );
    assert!(companion_tool_available(
        "typescript".to_owned(),
        None,
        Some(tsgo.to_string_lossy().into_owned())
    ));
    assert!(companion_tool_available(
        "sql".to_owned(),
        None,
        Some(sqls.to_string_lossy().into_owned())
    ));
    assert!(companion_tool_available(
        "html".to_owned(),
        None,
        None
    ));
    assert!(!companion_tool_available(
        "shell".to_owned(),
        None,
        None
    ));
    assert!(companion_binary_available_in(
        "typescript".to_owned(),
        Some(tsgo.to_string_lossy().into_owned())
    ));
    assert!(companion_binary_available_in(
        "sql".to_owned(),
        Some(sqls.to_string_lossy().into_owned())
    ));
    assert!(companion_binary_available_in("html".to_owned(), None));

    assert_eq!(
        companion_source_name("sql".to_owned()).as_deref(),
        Some("SQL")
    );
    assert_eq!(
        companion_provider_status("html".to_owned(), true, true, false).state,
        CompanionProviderState::Active
    );
    assert_eq!(
        companion_provider_status("sql".to_owned(), true, true, true).state,
        CompanionProviderState::Active
    );
    let _ = std::fs::remove_dir_all(&root);
}

#[test]
fn uni_ffi_api_covers_companion_languages_and_spelling() {
    // Companion routing status and capability helpers.
    let active = companion_provider_status("yaml".to_owned(), true, true, true);
    assert_eq!(active.language, "yaml");
    assert_eq!(active.provider_id.as_deref(), Some("yaml"));
    assert_eq!(active.provider_name, "YAML");
    assert_eq!(active.state, CompanionProviderState::Active);
    assert_eq!(active.active_capabilities.len(), 3);
    assert!(active.unavailable_capabilities.is_empty());

    let unavailable = companion_provider_status("yaml".to_owned(), true, true, false);
    assert_eq!(unavailable.state, CompanionProviderState::Unavailable);
    assert_eq!(
        unavailable.active_capabilities,
        vec!["Local syntax highlighting".to_owned()]
    );
    assert_eq!(
        unavailable.unavailable_capabilities,
        vec![
            "Completion and diagnostics".to_owned(),
            "Go to Definition and Find All References".to_owned(),
        ]
    );

    let capabilities = companion_capabilities("yaml".to_owned(), true, true, false);
    assert_eq!(capabilities.len(), 3);
    assert!(capabilities[0].available);
    assert!(!capabilities[1].available);
    assert!(!capabilities[2].available);

    assert!(!companion_binary_available("shell".to_owned()));
    assert!(!companion_binary_available("cobol".to_owned()));

    // Companion source names and local validators.
    assert_eq!(
        companion_source_name("tsx".to_owned()).as_deref(),
        Some("TypeScript")
    );
    assert_eq!(companion_source_name("shell".to_owned()), None);

    let json = validate_companion_document(
        "{\"a\": 1,}".to_owned(),
        "json".to_owned(),
        "/w/data.json".to_owned(),
    );
    assert_eq!(json.len(), 1);
    assert_eq!(json[0].source, "JSON");
    assert_eq!(json[0].code, "JSON001");
    assert_eq!(json[0].path, "/w/data.json");
    assert_eq!(json[0].start_line, 0);

    let yaml = validate_companion_document(
        "a: \"unclosed".to_owned(),
        "yaml".to_owned(),
        "/w/config.yaml".to_owned(),
    );
    assert_eq!(yaml.len(), 1);
    assert_eq!(yaml[0].source, "YAML");
    assert_eq!(yaml[0].code, "YAML001");

    // Offline spelling diagnostics.
    let spelling = check_spelling(
        "Recieve the configured value".to_owned(),
        "plaintext".to_owned(),
        vec!["configured".to_owned()],
    );
    assert_eq!(spelling.len(), 1);
    assert_eq!(spelling[0].code, "SPELL");
    assert_eq!(spelling[0].source, "Spelling");
    assert_eq!(spelling[0].severity, "info");
    assert_eq!(spelling[0].word, "Recieve");
    assert_eq!(spelling[0].suggestion.as_deref(), Some("Receive"));
    assert_eq!(spelling[0].start_line, 1);
    assert_eq!(spelling[0].start_column, 1);
    assert_eq!(spelling[0].end_line, 1);
    assert_eq!(spelling[0].end_column, 8);
}

#[test]
fn uni_ffi_api_exposes_offline_dotnet_discovery_readers_and_parser() {
    static NEXT: std::sync::atomic::AtomicUsize = std::sync::atomic::AtomicUsize::new(0);
    let root = std::env::temp_dir().join(format!(
        "mink-ffi-dotnet-{}-{}",
        std::process::id(),
        NEXT.fetch_add(1, std::sync::atomic::Ordering::Relaxed)
    ));
    let _ = std::fs::remove_dir_all(&root);
    let app_dir = root.join("App");
    std::fs::create_dir_all(app_dir.join("Properties")).unwrap();
    let project = app_dir.join("App.csproj");
    std::fs::write(
        &project,
        r#"<Project Sdk="Microsoft.NET.Sdk"><PropertyGroup><OutputType>Exe</OutputType><TargetFramework>net9.0</TargetFramework></PropertyGroup></Project>"#,
    )
    .unwrap();
    std::fs::write(
        app_dir.join("Properties/launchSettings.json"),
        r#"{"profiles":{"App":{"commandName":"Project"}}}"#,
    )
    .unwrap();

    let workspace = root.to_string_lossy().into_owned();
    let project_path = project.to_string_lossy().into_owned();
    let targets = dotnet_discover_targets(workspace.clone());
    assert_eq!(targets.targets.len(), 1);
    assert_eq!(targets.targets[0].kind, DotnetTargetKind::Project);
    assert!(targets.targets[0].is_runnable);

    let selection = dotnet_select_target(
        targets,
        None,
        project_path.clone(),
        DotnetConfiguration::Debug,
        None,
    );
    assert!(selection.is_valid);
    assert_eq!(selection.selection.framework.as_deref(), Some("net9.0"));

    let profiles = dotnet_inspect_launch_profiles(project_path.clone(), Some(workspace.clone()));
    assert!(profiles.profiles.iter().any(|profile| profile.name == "App"));

    let resolution = dotnet_resolve_unsaved_inputs(
        workspace.clone(),
        vec![DirtyDocumentInput {
            id: "doc-1".into(),
            path: Some(project_path.clone()),
            display_name: "App.csproj".into(),
            relative_detail: String::new(),
            is_untitled: false,
        }],
    );
    assert!(resolution.requires_confirmation);
    assert_eq!(resolution.affected_files.len(), 1);

    let diagnostic = dotnet_parse_build_diagnostic(
        "Program.cs(3,9): error CS0103: Missing name".into(),
        workspace,
        Some(project_path),
        Some("net9.0".into()),
    )
    .expect("parsed diagnostic");
    assert_eq!(diagnostic.severity, "error");
    assert_eq!(diagnostic.code, "CS0103");
    assert_eq!(diagnostic.framework.as_deref(), Some("net9.0"));
    assert_eq!(diagnostic.project_name, "App");
    assert_eq!(diagnostic.target_display, "App · net9.0");

    let _ = std::fs::remove_dir_all(&root);
}
