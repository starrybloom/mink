use mink_git::{git_branch_is_valid, git_commit_summary};
use mink_lsp::{
    check_spelling, companion_source_name, lsp_server_command, validate_companion_document,
};
use mink_plugins::{
    CompanionProviderState, builtin_plugin_count, companion_binary_available,
    companion_capabilities, companion_provider_status,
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
        Some("typescript-language-server")
    );
    assert_eq!(lsp_server_command("cobol".to_string()), None);

    assert_eq!(builtin_plugin_count(), 4);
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
