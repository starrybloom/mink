use mink_lsp::companion::{
    CompanionDiagnostic, CompanionDiagnosticsRouter, CompanionError, CompanionLspSession,
    validate_json_or_jsonc, validate_yaml_basic,
};
use mink_lsp::{companion_source_name, server_spec, validate_companion_document};
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicUsize, Ordering};
use std::time::{Duration, Instant};

static NEXT_ID: AtomicUsize = AtomicUsize::new(0);

struct TempDir {
    path: PathBuf,
}

impl TempDir {
    fn new(label: &str) -> Self {
        let id = NEXT_ID.fetch_add(1, Ordering::Relaxed);
        let path = std::env::temp_dir().join(format!(
            "mink-companion-{label}-{}-{id}",
            std::process::id()
        ));
        std::fs::create_dir_all(&path).expect("create temp dir");
        Self { path }
    }

    /// Creates a `PATH` directory with executable copies of the fake server.
    fn with_fake_servers(label: &str, commands: &[&str]) -> Self {
        let dir = Self::new(label);
        let fixture = Path::new(env!("CARGO_MANIFEST_DIR"))
            .join("../../../test/backend/lsp/companion/fixtures/fake_companion_lsp.py");
        let script = std::fs::read(&fixture).expect("read fake LSP fixture");
        for command in commands {
            let target = dir.path.join(command);
            std::fs::write(&target, &script).expect("write fake server");
            #[cfg(unix)]
            {
                use std::os::unix::fs::PermissionsExt;
                let mut permissions = std::fs::metadata(&target).expect("metadata").permissions();
                permissions.set_mode(0o755);
                std::fs::set_permissions(&target, permissions).expect("chmod");
            }
        }
        dir
    }
}

impl Drop for TempDir {
    fn drop(&mut self) {
        let _ = std::fs::remove_dir_all(&self.path);
    }
}

fn diagnostic(
    source: &str,
    code: &str,
    message: &str,
    path: &str,
    line: u32,
    start: u32,
    end: u32,
) -> CompanionDiagnostic {
    CompanionDiagnostic {
        source: source.to_owned(),
        code: code.to_owned(),
        message: message.to_owned(),
        severity: "error".to_owned(),
        path: path.to_owned(),
        start_line: line,
        start_column: start,
        end_line: line,
        end_column: end,
    }
}

#[cfg(unix)]
fn process_alive(pid: u32) -> bool {
    if pid == 0 {
        return false;
    }
    unsafe extern "C" {
        fn kill(pid: i32, sig: i32) -> i32;
    }
    if unsafe { kill(pid as i32, 0) } == 0 {
        return true;
    }
    std::io::Error::last_os_error().raw_os_error() == Some(libc::EPERM)
}

#[cfg(unix)]
fn wait_until_dead(pid: u32) -> bool {
    let deadline = Instant::now() + Duration::from_secs(3);
    while Instant::now() < deadline {
        if !process_alive(pid) {
            return true;
        }
        std::thread::sleep(Duration::from_millis(10));
    }
    !process_alive(pid)
}

// ---------------------------------------------------------------------------
// Server specs, source names and UniFFI mirrors
// ---------------------------------------------------------------------------

#[test]
fn companion_server_specs_resolve_to_expected_commands() {
    for (language, command) in [
        ("yaml", "yaml-language-server"),
        ("yml", "yaml-language-server"),
        ("json", "vscode-json-language-server"),
        ("jsonc", "vscode-json-language-server"),
        ("html", "vscode-html-language-server"),
        ("css", "vscode-css-language-server"),
        ("scss", "vscode-css-language-server"),
        ("less", "vscode-css-language-server"),
        ("razor", "rzls"),
    ] {
        let spec = server_spec(language).unwrap_or_else(|| panic!("spec for {language}"));
        assert_eq!(spec.command, command, "{language}");
        assert_eq!(spec.args, &["--stdio"], "{language}");
    }
    // TypeScript/JavaScript run the native Go tsgo server (#817), never the
    // npm typescript-language-server wrapper.
    for language in [
        "typescript",
        "ts",
        "tsx",
        "javascript",
        "js",
        "jsx",
    ] {
        let spec = server_spec(language).unwrap_or_else(|| panic!("spec for {language}"));
        assert_eq!(spec.command, "tsgo", "{language}");
        assert_eq!(spec.args, &["--lsp", "--stdio"], "{language}");
    }
    // SQL routes through postgres-language-server or sqls (#818).
    for language in ["sql", "pgsql", "psql"] {
        let spec = server_spec(language).unwrap_or_else(|| panic!("spec for {language}"));
        assert_eq!(spec.command, "postgres-language-server", "{language}");
        assert_eq!(spec.args, &["lsp-proxy"], "{language}");
    }
    let markdown = server_spec("markdown").expect("markdown spec");
    assert_eq!(markdown.command, "marksman");
    let mdx = server_spec("mdx").expect("mdx spec");
    assert_eq!(mdx.command, "marksman");
    assert!(server_spec("shell").is_none());
    assert!(server_spec("xml").is_none());
}

#[test]
fn companion_source_names_group_languages_and_hide_passive_ones() {
    for (language, source) in [
        ("typescript", "TypeScript"),
        ("ts", "TypeScript"),
        ("tsx", "TypeScript"),
        ("javascript", "JavaScript"),
        ("js", "JavaScript"),
        ("jsx", "JavaScript"),
        ("yaml", "YAML"),
        ("yml", "YAML"),
        ("json", "JSON"),
        ("jsonc", "JSON"),
        ("html", "HTML"),
        ("css", "CSS"),
        ("scss", "CSS"),
        ("less", "CSS"),
        ("markdown", "Markdown"),
        ("md", "Markdown"),
        ("mdx", "Markdown"),
        ("razor", "Razor"),
        ("cshtml", "Razor"),
        ("sql", "SQL"),
        ("pgsql", "SQL"),
        ("psql", "SQL"),
    ] {
        assert_eq!(
            companion_source_name(language.to_owned()).as_deref(),
            Some(source),
            "{language}"
        );
    }
    for language in [
        "shell",
        "dockerfile",
        "patch",
        "graphql",
        "protobuf",
        "toml",
        "xml",
        "xaml",
        "msbuild",
        "plaintext",
        "csharp",
        "cobol",
        "",
    ] {
        assert_eq!(
            companion_source_name(language.to_owned()),
            None,
            "{language}"
        );
    }
}

// ---------------------------------------------------------------------------
// Local JSON / JSONC validator
// ---------------------------------------------------------------------------

#[test]
fn json_validator_accepts_valid_documents() {
    for text in [
        "{}",
        "[]",
        r#"{"name": "mink", "enabled": true, "count": 42}"#,
        "[1, 2.5, -3e4, \"escaped \\\" quote \\u0041\", null, false]",
        "{\"nested\": {\"list\": [true, false, null]}}",
        "  {\n\t\"a\" : 1\n}\n",
    ] {
        let diagnostics = validate_json_or_jsonc(text, false, "/w/data.json");
        assert!(
            diagnostics.is_empty(),
            "expected valid JSON {text:?}, got {diagnostics:?}"
        );
    }
}

#[test]
fn json_validator_rejects_comments_but_jsonc_allows_them() {
    let text = "{\n  // note\n  \"a\": 1\n}";
    let json = validate_json_or_jsonc(text, false, "/w/data.json");
    assert_eq!(json.len(), 1, "{json:?}");
    assert_eq!(json[0].source, "JSON");
    assert_eq!(json[0].code, "JSON001");
    assert_eq!(json[0].severity, "error");
    assert_eq!(json[0].path, "/w/data.json");
    assert_eq!(json[0].start_line, 1);
    assert_eq!(json[0].start_column, 2);
    assert_eq!(json[0].end_line, 1);
    assert_eq!(json[0].end_column, 9);
    assert!(json[0].message.to_ascii_lowercase().contains("comment"));

    assert!(
        validate_json_or_jsonc(text, true, "/w/data.jsonc").is_empty(),
        "JSONC allows line comments"
    );
    let block = "{\n  /* block */\n  \"a\": 1\n}";
    assert!(
        validate_json_or_jsonc(block, true, "/w/data.jsonc").is_empty(),
        "JSONC allows block comments"
    );
    let block_json = validate_json_or_jsonc(block, false, "/w/data.json");
    assert_eq!(block_json.len(), 1, "{block_json:?}");
    assert_eq!(block_json[0].start_line, 1);
    assert_eq!(block_json[0].start_column, 2);
    assert_eq!(block_json[0].end_column, 13);
}

#[test]
fn json_validator_reports_structural_errors_with_utf16_ranges() {
    for (text, needle) in [
        ("{\"a\": 1,}", "comma"),
        ("{\"a\": }", "unexpected"),
        ("{\"a\": \"unterminated}", "string"),
        ("[1, 2", "array"),
        ("", "end"),
        ("{\"a\" 1}", ":"),
    ] {
        let diagnostics = validate_json_or_jsonc(text, false, "/w/bad.json");
        assert!(!diagnostics.is_empty(), "expected error for {text:?}");
        assert!(diagnostics.iter().all(|d| d.code == "JSON001"));
        assert!(
            diagnostics
                .iter()
                .any(|d| d.message.to_ascii_lowercase().contains(needle)),
            "expected message containing {needle:?} for {text:?}, got {diagnostics:?}"
        );
    }

    let utf16 = "{\"a\": \"😀\", \"b\": }";
    let diagnostics = validate_json_or_jsonc(utf16, false, "/w/emoji.json");
    let error = diagnostics.first().expect("diagnostic");
    assert_eq!(error.start_line, 0);
    assert_eq!(error.start_column, 17);
    assert_eq!(error.end_line, 0);
    assert_eq!(error.end_column, 18);

    // Error count is bounded for pathological input.
    let garbage = "{".repeat(10_000);
    let diagnostics = validate_json_or_jsonc(&garbage, false, "/w/garbage.json");
    assert!(!diagnostics.is_empty());
    assert!(diagnostics.len() <= 100, "{}", diagnostics.len());
}

// ---------------------------------------------------------------------------
// Local YAML validator
// ---------------------------------------------------------------------------

#[test]
fn yaml_validator_accepts_basic_documents() {
    for text in [
        "",
        "name: mink\nenabled: true\n",
        "services:\n  - name: api\n    port: 8080\n  - name: web\n",
        "# comment\nname: \"quoted value\"\nlist: [a, b]\n",
        "message: don't do that\nurl: https://example.com/path\n",
        "scripts:\n  build: |\n    dotnet build\n    echo done\n",
        "---\nkey: value\n...\n",
    ] {
        let diagnostics = validate_yaml_basic(text, "/w/config.yaml");
        assert!(
            diagnostics.is_empty(),
            "expected valid YAML {text:?}, got {diagnostics:?}"
        );
    }
}

#[test]
fn yaml_validator_reports_tabs_quotes_and_malformed_mappings() {
    let tabbed = "name: api\n\tport: 8080\n";
    let diagnostics = validate_yaml_basic(tabbed, "/w/config.yaml");
    assert_eq!(diagnostics.len(), 1, "{diagnostics:?}");
    assert_eq!(diagnostics[0].source, "YAML");
    assert_eq!(diagnostics[0].code, "YAML001");
    assert_eq!(diagnostics[0].severity, "error");
    assert_eq!(diagnostics[0].path, "/w/config.yaml");
    assert_eq!(diagnostics[0].start_line, 1);
    assert_eq!(diagnostics[0].start_column, 0);
    assert_eq!(diagnostics[0].end_line, 1);
    assert_eq!(diagnostics[0].end_column, 1);
    assert!(diagnostics[0].message.to_ascii_lowercase().contains("tab"));

    let quote = "name: \"recieve";
    let diagnostics = validate_yaml_basic(quote, "/w/config.yaml");
    assert_eq!(diagnostics.len(), 1, "{diagnostics:?}");
    assert_eq!(diagnostics[0].start_line, 0);
    assert_eq!(diagnostics[0].start_column, 6);
    assert_eq!(diagnostics[0].end_line, 0);
    assert_eq!(diagnostics[0].end_column, 14);
    assert!(
        diagnostics[0]
            .message
            .to_ascii_lowercase()
            .contains("quote")
    );

    let missing_key = ": value\n";
    let diagnostics = validate_yaml_basic(missing_key, "/w/config.yaml");
    assert_eq!(diagnostics.len(), 1, "{diagnostics:?}");
    assert_eq!(diagnostics[0].start_line, 0);
    assert_eq!(diagnostics[0].start_column, 0);
    assert_eq!(diagnostics[0].end_column, 1);

    let nested = "a: b: c\n";
    let diagnostics = validate_yaml_basic(nested, "/w/config.yaml");
    assert_eq!(diagnostics.len(), 1, "{diagnostics:?}");
    assert_eq!(diagnostics[0].start_line, 0);
    assert_eq!(diagnostics[0].start_column, 4);
    assert_eq!(diagnostics[0].end_column, 5);

    let list_missing_key = "- : value\n";
    let diagnostics = validate_yaml_basic(list_missing_key, "/w/config.yaml");
    assert_eq!(diagnostics.len(), 1, "{diagnostics:?}");
    assert!(diagnostics[0].message.to_ascii_lowercase().contains("key"));
}

#[test]
fn yaml_validator_reports_inconsistent_indentation_and_handles_utf16() {
    let text = "a:\n  b: 1\n c: 2\n";
    let diagnostics = validate_yaml_basic(text, "/w/config.yaml");
    assert_eq!(diagnostics.len(), 1, "{diagnostics:?}");
    assert_eq!(diagnostics[0].start_line, 2);
    assert_eq!(diagnostics[0].start_column, 0);
    assert_eq!(diagnostics[0].end_line, 2);
    assert_eq!(diagnostics[0].end_column, 1);
    assert!(
        diagnostics[0]
            .message
            .to_ascii_lowercase()
            .contains("indent")
    );

    let utf16 = "emoji: \"😀\"\nname: \"recieve\n";
    let diagnostics = validate_yaml_basic(utf16, "/w/config.yaml");
    assert_eq!(diagnostics.len(), 1, "{diagnostics:?}");
    assert_eq!(diagnostics[0].start_line, 1);
    assert_eq!(diagnostics[0].start_column, 6);
    assert_eq!(diagnostics[0].end_column, 14);

    // Must never panic on malformed or exotic input.
    for text in [
        "\u{0}\u{fffd}",
        ":::",
        "\t\t\t",
        "a: ''''",
        "a: \"\\",
        "---\n---\n",
    ] {
        let _ = validate_yaml_basic(text, "/w/weird.yaml");
    }
}

#[test]
fn validate_companion_document_routes_json_and_yaml_locally() {
    let json = validate_companion_document(
        "{\"a\": 1,}".to_owned(),
        "json".to_owned(),
        "/w/a.json".to_owned(),
    );
    assert!(!json.is_empty());
    assert_eq!(json[0].source, "JSON");

    let jsonc = validate_companion_document(
        "{\n// comment\n\"a\": 1\n}".to_owned(),
        "jsonc".to_owned(),
        "/w/a.jsonc".to_owned(),
    );
    assert!(jsonc.is_empty());

    let yaml = validate_companion_document(
        "a: \"unclosed".to_owned(),
        "yml".to_owned(),
        "/w/a.yaml".to_owned(),
    );
    assert_eq!(yaml.len(), 1);
    assert_eq!(yaml[0].source, "YAML");

    assert!(
        validate_companion_document("plain".to_owned(), "shell".to_owned(), "/w/a.sh".to_owned())
            .is_empty()
    );
    assert!(
        validate_companion_document("plain".to_owned(), "unknown".to_owned(), "/w/a".to_owned())
            .is_empty()
    );
}

// ---------------------------------------------------------------------------
// Companion diagnostics router isolation
// ---------------------------------------------------------------------------

#[test]
fn router_isolates_diagnostics_per_source_language_and_document() {
    let mut router = CompanionDiagnosticsRouter::new();
    let ts = diagnostic("TypeScript", "TS001", "ts issue", "/w/app.ts", 0, 0, 5);
    let ts_other = diagnostic("TypeScript", "TS002", "ts other", "/w/other.ts", 1, 2, 6);
    let yaml = diagnostic("YAML", "YAML001", "yaml issue", "/w/config.yaml", 0, 1, 4);
    let json = diagnostic("JSON", "JSON001", "json issue", "/w/data.json", 2, 0, 2);
    router.set_diagnostics("TypeScript", "typescript", "/w/app.ts", vec![ts.clone()]);
    router.set_diagnostics(
        "TypeScript",
        "typescript",
        "/w/other.ts",
        vec![ts_other.clone()],
    );
    router.set_diagnostics("YAML", "yaml", "/w/config.yaml", vec![yaml.clone()]);
    router.set_diagnostics("JSON", "json", "/w/data.json", vec![json.clone()]);

    assert_eq!(
        router.diagnostics_for_document("TypeScript", "typescript", "/w/app.ts"),
        vec![ts.clone()]
    );
    assert_eq!(
        router.diagnostics_for_source("TypeScript"),
        vec![ts.clone(), ts_other.clone()]
    );
    assert_eq!(router.diagnostics_for_language("yaml"), vec![yaml.clone()]);
    assert_eq!(router.all_diagnostics().len(), 4);

    // Replacing one document's report leaves every other provider intact.
    let replacement = diagnostic("TypeScript", "TS003", "replaced", "/w/app.ts", 3, 1, 2);
    router.replace_diagnostics("typescript", "/w/app.ts", vec![replacement.clone()]);
    assert_eq!(
        router.diagnostics_for_document("TypeScript", "typescript", "/w/app.ts"),
        vec![replacement.clone()]
    );
    assert_eq!(router.diagnostics_for_source("YAML"), vec![yaml.clone()]);
    assert_eq!(router.diagnostics_for_source("JSON"), vec![json.clone()]);
    assert_eq!(
        router.diagnostics_for_document("TypeScript", "typescript", "/w/other.ts"),
        vec![ts_other.clone()]
    );

    // Clearing/fixing a document clears only that document.
    router.replace_diagnostics("typescript", "/w/app.ts", vec![]);
    assert!(
        router
            .diagnostics_for_document("TypeScript", "typescript", "/w/app.ts")
            .is_empty()
    );
    assert_eq!(router.diagnostics_for_source("YAML"), vec![yaml.clone()]);
    assert_eq!(
        router.diagnostics_for_document("TypeScript", "typescript", "/w/other.ts"),
        vec![ts_other.clone()]
    );

    // Replacing diagnostics for the whole TypeScript source leaves YAML and JSON.
    router.clear_document("TypeScript", "typescript", "/w/other.ts");
    assert!(router.diagnostics_for_source("TypeScript").is_empty());
    assert_eq!(router.diagnostics_for_source("YAML"), vec![yaml.clone()]);
    assert_eq!(router.diagnostics_for_source("JSON"), vec![json.clone()]);

    // Restarting a provider with no running session clears only that provider.
    router
        .restart_provider("typescript")
        .expect("restart without session");
    assert!(router.diagnostics_for_source("TypeScript").is_empty());
    assert_eq!(router.diagnostics_for_source("YAML"), vec![yaml.clone()]);
    assert_eq!(router.diagnostics_for_source("JSON"), vec![json.clone()]);
}

#[test]
fn router_local_validators_replace_only_their_document() {
    let mut router = CompanionDiagnosticsRouter::new();
    let ts = diagnostic("TypeScript", "TS001", "ts issue", "/w/app.ts", 0, 0, 5);
    router.set_diagnostics("TypeScript", "typescript", "/w/app.ts", vec![ts.clone()]);

    let first = router.validate_document("json", "/w/data.json", "{\"a\": 1,}");
    assert!(!first.is_empty());
    assert_eq!(router.diagnostics_for_source("JSON"), first);
    assert_eq!(
        router.diagnostics_for_source("TypeScript"),
        vec![ts.clone()]
    );

    // Fixing the JSON document clears only JSON.
    let fixed = router.validate_document("json", "/w/data.json", "{\"a\": 1}");
    assert!(fixed.is_empty());
    assert!(router.diagnostics_for_source("JSON").is_empty());
    assert_eq!(
        router.diagnostics_for_source("TypeScript"),
        vec![ts.clone()]
    );

    let yaml = router.validate_document("yaml", "/w/config.yaml", "key: \"unclosed");
    assert_eq!(yaml.len(), 1);
    assert_eq!(yaml[0].source, "YAML");
    assert_eq!(
        router.diagnostics_for_source("TypeScript"),
        vec![ts.clone()]
    );

    // JSONC comments are accepted while plain JSON rejects them.
    assert!(
        router
            .validate_document("jsonc", "/w/config.jsonc", "{\n// ok\n\"a\": 1\n}")
            .is_empty()
    );
    assert!(
        !router
            .validate_document("json", "/w/plain.json", "{\n// no\n\"a\": 1\n}")
            .is_empty()
    );
    assert_eq!(router.diagnostics_for_source("TypeScript"), vec![ts]);
}

// ---------------------------------------------------------------------------
// Stdio session lifecycle with a deterministic fake server
// ---------------------------------------------------------------------------

#[test]
fn session_missing_binary_is_unavailable_without_spawning() {
    let empty = TempDir::new("empty-path");
    let spec = server_spec("yaml").expect("yaml spec");
    let result = CompanionLspSession::spawn_in(
        spec,
        "yaml",
        None,
        &[empty.path.clone()],
        Duration::from_secs(2),
    );
    let error = match result {
        Ok(_) => panic!("spawning without a binary must fail"),
        Err(error) => error,
    };
    assert!(
        matches!(error, CompanionError::Unavailable { .. }),
        "{error:?}"
    );
    assert!(error.is_unavailable());

    let mut router = CompanionDiagnosticsRouter::with_path_dirs(
        vec![empty.path.clone()],
        Duration::from_secs(2),
    );
    let error = router
        .open_document("yaml", "/w/config.yaml", "broken")
        .expect_err("missing binary must not spawn");
    assert!(
        matches!(error, CompanionError::Unavailable { .. }),
        "{error:?}"
    );
    assert!(router.diagnostics_for_source("YAML").is_empty());
}

#[test]
fn session_open_change_publish_and_clean_drop() {
    let servers = TempDir::with_fake_servers("session", &["yaml-language-server"]);
    let spec = server_spec("yaml").expect("yaml spec");
    let mut session = CompanionLspSession::spawn_in(
        spec,
        "yaml",
        None,
        &[servers.path.clone()],
        Duration::from_secs(5),
    )
    .expect("spawn fake yaml server");
    let pid = session.pid();
    assert!(session.is_running());

    session
        .open_document("/w/config.yaml", 1, "broken")
        .expect("didOpen");
    let published = session
        .next_diagnostics(Duration::from_secs(5))
        .expect("publishDiagnostics after didOpen");
    assert_eq!(published.uri, "file:///w/config.yaml");
    assert_eq!(published.path.as_deref(), Some("/w/config.yaml"));
    assert_eq!(published.version, Some(1));
    assert_eq!(published.diagnostics.len(), 1);
    let first = &published.diagnostics[0];
    assert_eq!(first.source, "Fake YAML");
    assert_eq!(first.code, "FAKE001");
    assert_eq!(first.severity, "error");
    assert_eq!(first.path, "/w/config.yaml");
    assert_eq!(first.message, "Fake YAML issue");
    assert_eq!(first.start_line, 0);
    assert_eq!(first.start_column, 0);
    assert_eq!(first.end_line, 0);
    assert_eq!(first.end_column, 5);

    session
        .change_document("/w/config.yaml", 2, "clean")
        .expect("didChange");
    let cleared = session
        .next_diagnostics(Duration::from_secs(5))
        .expect("publishDiagnostics after didChange");
    assert_eq!(cleared.version, Some(2));
    assert!(cleared.diagnostics.is_empty());

    session
        .change_document("/w/config.yaml", 3, "recieve")
        .expect("didChange");
    let again = session
        .next_diagnostics(Duration::from_secs(5))
        .expect("publishDiagnostics after second didChange");
    assert_eq!(again.diagnostics.len(), 1);

    session.close_document("/w/config.yaml").expect("didClose");
    let closed = session
        .next_diagnostics(Duration::from_secs(5))
        .expect("publishDiagnostics after didClose");
    assert!(closed.diagnostics.is_empty());

    assert!(process_alive(pid));
    drop(session);
    #[cfg(unix)]
    assert!(
        wait_until_dead(pid),
        "drop must terminate and reap the child"
    );
}

#[test]
fn router_reuses_sessions_and_restart_drops_only_its_own_provider() {
    let servers = TempDir::with_fake_servers("router", &["yaml-language-server", "tsgo"]);
    let mut router = CompanionDiagnosticsRouter::with_path_dirs(
        vec![servers.path.clone()],
        Duration::from_secs(5),
    );

    router
        .open_document("typescript", "/w/app.ts", "broken")
        .expect("open TS");
    assert_eq!(
        router
            .pump_diagnostics("typescript", Duration::from_secs(5))
            .expect("pump TS"),
        1
    );
    let ts = router.diagnostics_for_source("TypeScript");
    assert_eq!(ts.len(), 1);
    assert_eq!(ts[0].message, "Fake TS issue");
    assert_eq!(ts[0].path, "/w/app.ts");

    router
        .open_document("yaml", "/w/config.yaml", "broken")
        .expect("open YAML");
    assert_eq!(
        router
            .pump_diagnostics("yaml", Duration::from_secs(5))
            .expect("pump YAML"),
        1
    );
    let yaml = router.diagnostics_for_source("YAML");
    assert_eq!(yaml.len(), 1);
    assert_eq!(yaml[0].message, "Fake YAML issue");
    assert_eq!(yaml[0].path, "/w/config.yaml");

    // Fixing TypeScript clears only TypeScript; YAML stays intact.
    router
        .change_document("typescript", "/w/app.ts", "clean")
        .expect("change TS");
    assert_eq!(
        router
            .pump_diagnostics("typescript", Duration::from_secs(5))
            .expect("pump TS clean"),
        1
    );
    assert!(router.diagnostics_for_source("TypeScript").is_empty());
    assert_eq!(router.diagnostics_for_source("YAML"), yaml.clone());

    // Restarting TypeScript cleanly drops its old session, reopens its
    // documents and leaves every YAML diagnostic untouched.
    let old_pid = router
        .session_pid("TypeScript", "typescript")
        .expect("TS session pid");
    router
        .change_document("typescript", "/w/app.ts", "broken")
        .expect("break TS again");
    router
        .pump_diagnostics("typescript", Duration::from_secs(5))
        .expect("pump TS broken");
    assert_eq!(router.diagnostics_for_source("TypeScript").len(), 1);

    router.restart_provider("typescript").expect("restart TS");
    #[cfg(unix)]
    assert!(
        wait_until_dead(old_pid),
        "restart must terminate the old child"
    );
    let new_pid = router
        .session_pid("TypeScript", "typescript")
        .expect("new TS session pid");
    assert_ne!(new_pid, old_pid);
    assert_eq!(router.diagnostics_for_source("YAML"), yaml.clone());

    // The reopened broken document publishes diagnostics again after restart.
    router
        .pump_diagnostics("typescript", Duration::from_secs(5))
        .expect("pump reopened TS");
    assert_eq!(router.diagnostics_for_source("TypeScript").len(), 1);
    assert_eq!(router.diagnostics_for_source("YAML"), yaml.clone());

    // Closing the YAML document clears only YAML and keeps TypeScript.
    router
        .close_document("yaml", "/w/config.yaml")
        .expect("close YAML");
    assert!(router.diagnostics_for_source("YAML").is_empty());
    assert_eq!(router.diagnostics_for_source("TypeScript").len(), 1);

    drop(router);
    #[cfg(unix)]
    {
        assert!(wait_until_dead(new_pid), "router drop must reap sessions");
    }
}
