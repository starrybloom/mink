use std::path::{Path, PathBuf};
use std::process::Command;
use std::sync::atomic::{AtomicUsize, Ordering};
use std::sync::{Arc, Condvar, Mutex};
use std::time::{Duration, Instant};

use mink_lsp::csharp::listener::LanguageDiagnostic;
use mink_lsp::csharp::listener::LanguageListener;
use mink_lsp::sql::{
    POSTGRES_SPEC, SQLS_SPEC, SqlBackendChoice, is_sql_language, select_sql_backend,
    select_sql_backend_with_home, select_sql_backend_with_user_config, sqls_args,
};
use mink_lsp::{LanguageServerSession, server_spec};

static NEXT_ID: AtomicUsize = AtomicUsize::new(0);

struct TempDir {
    path: PathBuf,
}

impl TempDir {
    fn new(label: &str) -> Self {
        let id = NEXT_ID.fetch_add(1, Ordering::Relaxed);
        let path = std::env::temp_dir().join(format!(
            "mink-sql-{label}-{}-{id}",
            std::process::id()
        ));
        let _ = std::fs::remove_dir_all(&path);
        std::fs::create_dir_all(&path).expect("create temp dir");
        Self { path }
    }
}

impl Drop for TempDir {
    fn drop(&mut self) {
        let _ = std::fs::remove_dir_all(&self.path);
    }
}

fn write_file(path: &Path, contents: &str) {
    if let Some(parent) = path.parent() {
        std::fs::create_dir_all(parent).expect("create parent");
    }
    std::fs::write(path, contents).expect("write file");
}

fn fixture() -> PathBuf {
    Path::new(env!("CARGO_MANIFEST_DIR"))
        .join("../../../test/backend/lsp/engine/fixtures/fake_engine_lsp.py")
}

fn install_tool(tools_dir: &Path, tool_name: &str) -> PathBuf {
    let target = tools_dir.join(tool_name).join(tool_name);
    std::fs::create_dir_all(target.parent().expect("parent")).expect("create tool dir");
    std::fs::copy(fixture(), &target).expect("copy fixture");
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        let mut permissions = std::fs::metadata(&target).expect("metadata").permissions();
        permissions.set_mode(0o755);
        std::fs::set_permissions(&target, permissions).expect("chmod");
    }
    target
}

struct ReadyListener {
    ready: Mutex<bool>,
    failed: Mutex<Option<String>>,
    changed: Condvar,
}

impl ReadyListener {
    fn new() -> Arc<Self> {
        Arc::new(Self {
            ready: Mutex::new(false),
            failed: Mutex::new(None),
            changed: Condvar::new(),
        })
    }

    fn wait_ready(&self) {
        let guard = self.ready.lock().unwrap();
        let (guard, _) = self
            .changed
            .wait_timeout_while(guard, Duration::from_secs(10), |ready| !*ready)
            .unwrap();
        assert!(*guard, "timed out waiting for ready; failed: {:?}", self.failed.lock().unwrap());
    }
}

impl LanguageListener for ReadyListener {
    fn status(&self, state: String, _detail: String, _attempt: u32, _delay_seconds: u32) {
        if state == "ready" {
            *self.ready.lock().unwrap() = true;
            self.changed.notify_all();
        } else if state == "failed" {
            *self.failed.lock().unwrap() = Some(_detail);
            self.changed.notify_all();
        }
    }

    fn diagnostics(&self, _path: String, _version: i64, _items: Vec<LanguageDiagnostic>) {}
}

fn wait_for_file(path: &Path) -> String {
    let deadline = Instant::now() + Duration::from_secs(5);
    loop {
        if let Ok(text) = std::fs::read_to_string(path) {
            return text;
        }
        assert!(Instant::now() < deadline, "timed out waiting for {}", path.display());
        std::thread::sleep(Duration::from_millis(10));
    }
}

// ---------------------------------------------------------------------------
// Server specs: sqls must never receive a stdio flag
// ---------------------------------------------------------------------------

#[test]
fn sql_specs_use_expected_commands_and_never_pass_stdio_to_sqls() {
    assert_eq!(POSTGRES_SPEC.language, "sql");
    assert_eq!(POSTGRES_SPEC.command, "postgres-language-server");
    assert_eq!(POSTGRES_SPEC.args, &["lsp-proxy"]);

    assert_eq!(SQLS_SPEC.language, "sql");
    assert_eq!(SQLS_SPEC.command, "sqls");
    assert!(SQLS_SPEC.args.is_empty(), "{:?}", SQLS_SPEC.args);
    for argument in SQLS_SPEC.args {
        assert_ne!(*argument, "--stdio");
        assert_ne!(*argument, "-stdio");
    }

    for alias in ["sql", "pgsql", "psql", "SQL", "  Psql  "] {
        let spec = server_spec(alias).unwrap_or_else(|| panic!("spec for {alias}"));
        assert_eq!(spec.command, "postgres-language-server");
        assert_eq!(spec.args, &["lsp-proxy"]);
    }
    assert!(is_sql_language("sql"));
    assert!(is_sql_language("pgsql"));
    assert!(is_sql_language("PSQL"));
    assert!(!is_sql_language("typescript"));
    assert!(!is_sql_language(""));
}

// ---------------------------------------------------------------------------
// Deterministic backend selection
// ---------------------------------------------------------------------------

#[test]
fn select_sql_backend_honors_project_config_and_percent_extensions() {
    let workspace = TempDir::new("select");
    let root = &workspace.path;
    let sql_file = root.join("query.sql");
    let pgsql_file = root.join("query.pgsql");
    let psql_file = root.join("query.psql");

    // No config, default priority: Postgres preferred over sqls.
    assert_eq!(
        select_sql_backend(Some(&sql_file), Some(root), true, true),
        Some(SqlBackendChoice::Postgres)
    );
    assert_eq!(
        select_sql_backend(Some(&sql_file), Some(root), false, true),
        Some(SqlBackendChoice::Sqls)
    );
    assert_eq!(select_sql_backend(Some(&sql_file), Some(root), false, false), None);

    // pg extensions prefer Postgres, falling back to sqls.
    for file in [&pgsql_file, &psql_file] {
        assert_eq!(
            select_sql_backend(Some(file), Some(root), true, true),
            Some(SqlBackendChoice::Postgres),
            "{}",
            file.display()
        );
        assert_eq!(
            select_sql_backend(Some(file), Some(root), false, true),
            Some(SqlBackendChoice::Sqls)
        );
        assert_eq!(select_sql_backend(Some(file), Some(root), false, false), None);
    }

    // Workspace config files select Postgres.
    for config in ["postgres-language-server.jsonc", "postgrestools.jsonc"] {
        let ws = TempDir::new("pg-config");
        write_file(&ws.path.join(config), "{}");
        assert_eq!(
            select_sql_backend(Some(&ws.path.join("query.sql")), Some(&ws.path), true, true),
            Some(SqlBackendChoice::Postgres),
            "{config}"
        );
        assert_eq!(
            select_sql_backend(Some(&ws.path.join("query.sql")), Some(&ws.path), false, true),
            Some(SqlBackendChoice::Sqls),
            "{config} falls back to sqls"
        );
        assert_eq!(
            select_sql_backend(Some(&ws.path.join("query.sql")), Some(&ws.path), false, false),
            None
        );
    }

    // sqls.yml selects sqls, falling back to Postgres.
    let sqls_ws = TempDir::new("sqls-config");
    write_file(&sqls_ws.path.join("sqls.yml"), "connections: {}\n");
    assert_eq!(
        select_sql_backend(
            Some(&sqls_ws.path.join("query.sql")),
            Some(&sqls_ws.path),
            true,
            true
        ),
        Some(SqlBackendChoice::Sqls)
    );
    assert_eq!(
        select_sql_backend(
            Some(&sqls_ws.path.join("query.sql")),
            Some(&sqls_ws.path),
            true,
            false
        ),
        Some(SqlBackendChoice::Postgres)
    );
    assert_eq!(
        select_sql_backend(
            Some(&sqls_ws.path.join("query.sql")),
            Some(&sqls_ws.path),
            false,
            false
        ),
        None
    );

    // A .pgsql file outranks sqls.yml.
    assert_eq!(
        select_sql_backend(
            Some(&sqls_ws.path.join("query.pgsql")),
            Some(&sqls_ws.path),
            true,
            true
        ),
        Some(SqlBackendChoice::Postgres)
    );
}

#[test]
fn select_sql_backend_considers_user_sqls_config() {
    let workspace = TempDir::new("user-config");
    let file = workspace.path.join("query.sql");
    assert_eq!(
        select_sql_backend_with_user_config(Some(&file), Some(&workspace.path), true, true, true),
        Some(SqlBackendChoice::Sqls)
    );
    assert_eq!(
        select_sql_backend_with_user_config(Some(&file), Some(&workspace.path), true, false, true),
        Some(SqlBackendChoice::Postgres)
    );
    assert_eq!(
        select_sql_backend_with_user_config(Some(&file), Some(&workspace.path), false, false, true),
        None
    );
    // Explicit .pgsql still outranks a user sqls config.
    assert_eq!(
        select_sql_backend_with_user_config(
            Some(&workspace.path.join("query.pgsql")),
            Some(&workspace.path),
            true,
            true,
            true
        ),
        Some(SqlBackendChoice::Postgres)
    );

    // The ~/.config/sqls/config.yml probe is a pure helper over an explicit home.
    let home = TempDir::new("user-home");
    write_file(
        &home.path.join(".config/sqls/config.yml"),
        "connections: {}\n",
    );
    assert_eq!(
        select_sql_backend_with_home(
            Some(&file),
            Some(&workspace.path),
            true,
            true,
            Some(&home.path)
        ),
        Some(SqlBackendChoice::Sqls)
    );
    assert_eq!(
        select_sql_backend_with_home(Some(&file), Some(&workspace.path), true, true, None),
        Some(SqlBackendChoice::Postgres)
    );
    // select_sql_backend itself is pure over workspace markers only.
    assert_eq!(
        select_sql_backend(Some(&file), Some(&workspace.path), true, true),
        Some(SqlBackendChoice::Postgres)
    );
}

#[test]
fn sqls_args_appends_config_only_when_workspace_config_exists() {
    let workspace = TempDir::new("args");
    assert!(sqls_args(Some(&workspace.path)).is_empty());
    assert!(sqls_args(None).is_empty());

    let config = workspace.path.join("sqls.yml");
    write_file(&config, "connections: {}\n");
    let args = sqls_args(Some(&workspace.path));
    assert_eq!(
        args,
        vec!["-config".to_owned(), config.to_string_lossy().into_owned()]
    );
    assert!(!args.iter().any(|arg| arg == "--stdio" || arg == "-stdio"));
}

// ---------------------------------------------------------------------------
// open_stdio routing through the SQL backend selector
// ---------------------------------------------------------------------------

#[test]
fn open_stdio_routes_sql_to_sqls_with_config_argument() {
    let workspace = TempDir::new("open-sqls");
    let tools = TempDir::new("open-sqls-tools");
    let config = workspace.path.join("sqls.yml");
    write_file(&config, "connections: {}\n");
    install_tool(&tools.path, "sqls");
    let listener = ReadyListener::new();

    let session = LanguageServerSession::open_stdio(
        "sql".to_owned(),
        workspace.path.to_string_lossy().into_owned(),
        Some(tools.path.to_string_lossy().into_owned()),
        listener.clone(),
    )
    .expect("open sqls session");
    listener.wait_ready();

    let argv = wait_for_file(&workspace.path.join("mink-fake-lsp-argv.txt"));
    assert!(argv.contains("-config"), "{argv}");
    assert!(argv.contains("sqls.yml"), "{argv}");
    assert!(!argv.contains("--stdio"), "{argv}");
    assert!(!argv.contains("-stdio"), "{argv}");
    drop(session);
}

#[test]
fn open_stdio_routes_postgres_config_to_lsp_proxy() {
    let workspace = TempDir::new("open-postgres");
    let tools = TempDir::new("open-postgres-tools");
    write_file(&workspace.path.join("postgres-language-server.jsonc"), "{}");
    install_tool(&tools.path, "postgres-language-server");
    install_tool(&tools.path, "sqls");
    let listener = ReadyListener::new();

    let session = LanguageServerSession::open_stdio(
        "pgsql".to_owned(),
        workspace.path.to_string_lossy().into_owned(),
        Some(tools.path.to_string_lossy().into_owned()),
        listener.clone(),
    )
    .expect("open postgres session");
    listener.wait_ready();

    let argv = wait_for_file(&workspace.path.join("mink-fake-lsp-argv.txt"));
    assert!(argv.contains("lsp-proxy"), "{argv}");
    assert!(!argv.contains("-config"), "{argv}");
    drop(session);
}

// ---------------------------------------------------------------------------
// Provisioning script
// ---------------------------------------------------------------------------

fn provision_script() -> PathBuf {
    Path::new(env!("CARGO_MANIFEST_DIR"))
        .join("../../../scripts/provision-companion-tools.sh")
}

#[test]
fn provision_script_copies_present_tools_and_skips_missing_ones() {
    let root = TempDir::new("provision");
    let source = root.path.join("source");
    write_file(&source.join("tsgo/tsgo"), "#!/bin/sh\necho tsgo\n");
    let dest = root.path.join("dest");

    let output = Command::new("/bin/sh")
        .arg(provision_script())
        .env("COMPANION_TOOLS_DIR", &source)
        .env("COMPANION_TOOLS_DEST_DIR", &dest)
        .env_remove("COMPANION_TOOLS_FROM_PATH")
        .env_remove("COMPANION_REQUIRE_TOOLS")
        .env_remove("COMPANION_TOOLS")
        .output()
        .expect("run provisioning script");
    let combined = format!(
        "{}{}",
        String::from_utf8_lossy(&output.stdout),
        String::from_utf8_lossy(&output.stderr)
    );
    assert!(output.status.success(), "{combined}");
    let provisioned = dest.join("tsgo/tsgo");
    assert!(provisioned.is_file(), "{combined}");
    assert_eq!(
        std::fs::read_to_string(&provisioned).unwrap(),
        "#!/bin/sh\necho tsgo\n"
    );
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        let mode = std::fs::metadata(&provisioned).unwrap().permissions().mode();
        assert_ne!(mode & 0o111, 0, "provisioned binary is executable");
    }
    assert!(!dest.join("postgres-language-server").exists());
    assert!(!dest.join("sqls").exists());
    assert!(combined.contains("postgres-language-server"), "{combined}");
    assert!(combined.contains("sqls"), "{combined}");
    assert!(
        combined.to_ascii_lowercase().contains("skip"),
        "{combined}"
    );
}

#[test]
fn provision_script_fails_when_required_tool_is_missing() {
    let root = TempDir::new("provision-required");
    let source = root.path.join("source");
    std::fs::create_dir_all(&source).unwrap();
    let dest = root.path.join("dest");

    let output = Command::new("/bin/sh")
        .arg(provision_script())
        .env("COMPANION_TOOLS_DIR", &source)
        .env("COMPANION_TOOLS_DEST_DIR", &dest)
        .env("COMPANION_REQUIRE_TOOLS", "sqls")
        .env_remove("COMPANION_TOOLS_FROM_PATH")
        .output()
        .expect("run provisioning script");
    let combined = format!(
        "{}{}",
        String::from_utf8_lossy(&output.stdout),
        String::from_utf8_lossy(&output.stderr)
    );
    assert!(!output.status.success(), "{combined}");
    assert!(combined.contains("sqls"), "{combined}");
    assert!(
        combined.to_ascii_lowercase().contains("required"),
        "{combined}"
    );
}

#[test]
fn provision_script_can_fall_back_to_path_when_opted_in() {
    let root = TempDir::new("provision-path");
    let source = root.path.join("source");
    std::fs::create_dir_all(&source).unwrap();
    let bin = root.path.join("bin");
    let sqls = bin.join("sqls");
    write_file(&sqls, "#!/bin/sh\necho sqls\n");
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        let mut permissions = std::fs::metadata(&sqls).unwrap().permissions();
        permissions.set_mode(0o755);
        std::fs::set_permissions(&sqls, permissions).unwrap();
    }
    let dest = root.path.join("dest");
    let path_env = format!("{}:/usr/bin:/bin", bin.display());

    let output = Command::new("/bin/sh")
        .arg(provision_script())
        .arg("--from-path")
        .arg("--tool")
        .arg("sqls")
        .env("COMPANION_TOOLS_DIR", &source)
        .env("COMPANION_TOOLS_DEST_DIR", &dest)
        .env("PATH", &path_env)
        .env_remove("COMPANION_REQUIRE_TOOLS")
        .output()
        .expect("run provisioning script");
    let combined = format!(
        "{}{}",
        String::from_utf8_lossy(&output.stdout),
        String::from_utf8_lossy(&output.stderr)
    );
    assert!(output.status.success(), "{combined}");
    let provisioned = dest.join("sqls/sqls");
    assert!(provisioned.is_file(), "{combined}");
    assert_eq!(
        std::fs::read_to_string(&provisioned).unwrap(),
        "#!/bin/sh\necho sqls\n"
    );
    assert!(!dest.join("tsgo").exists());
}

#[test]
fn provision_script_copies_full_tool_directory_including_runtime_files() {
    let root = TempDir::new("provision-dir");
    let source = root.path.join("source");
    let tsgo_dir = source.join("tsgo");
    write_file(&tsgo_dir.join("tsgo"), "#!/bin/sh\necho tsgo\n");
    write_file(&tsgo_dir.join("lib.d.ts"), "// stdlib\n");
    write_file(&tsgo_dir.join("LICENSE"), "Apache-2.0\n");
    let dest = root.path.join("dest");

    let output = Command::new("/bin/sh")
        .arg(provision_script())
        .arg("--tool")
        .arg("tsgo")
        .arg("--require")
        .arg("tsgo")
        .env("COMPANION_TOOLS_DIR", &source)
        .env("COMPANION_TOOLS_DEST_DIR", &dest)
        .output()
        .expect("run provisioning script");
    let combined = format!(
        "{}{}",
        String::from_utf8_lossy(&output.stdout),
        String::from_utf8_lossy(&output.stderr)
    );
    assert!(output.status.success(), "{combined}");
    assert!(dest.join("tsgo/tsgo").is_file(), "{combined}");
    assert_eq!(
        std::fs::read_to_string(dest.join("tsgo/lib.d.ts")).unwrap(),
        "// stdlib\n"
    );
    assert_eq!(
        std::fs::read_to_string(dest.join("tsgo/LICENSE")).unwrap(),
        "Apache-2.0\n"
    );
}
