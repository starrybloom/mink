//! SQL language-server routing (#818).
//!
//! Mink supports two SQL servers:
//!
//! * `postgres-language-server` (formerly `postgrestools`) speaking LSP via
//!   `lsp-proxy`;
//! * `sqls`, which speaks LSP over stdio by default and rejects `--stdio` /
//!   `-stdio` flags. A workspace `sqls.yml` is forwarded as `-config <path>`.

use std::path::Path;

use crate::ServerSpec;

pub const POSTGRES_COMMAND: &str = "postgres-language-server";
pub const SQLS_COMMAND: &str = "sqls";
pub const SQLS_CONFIG_FILE: &str = "sqls.yml";
pub const POSTGRES_CONFIG_FILES: [&str; 2] = [
    "postgres-language-server.jsonc",
    "postgrestools.jsonc",
];

pub const POSTGRES_SPEC: ServerSpec = ServerSpec {
    language: "sql",
    command: POSTGRES_COMMAND,
    args: &["lsp-proxy"],
};

/// `sqls` speaks stdio by default; it must never receive a stdio flag.
pub const SQLS_SPEC: ServerSpec = ServerSpec {
    language: "sql",
    command: SQLS_COMMAND,
    args: &[],
};

/// Selected SQL language server.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub enum SqlBackendChoice {
    Postgres,
    Sqls,
}

impl SqlBackendChoice {
    pub fn spec(self) -> ServerSpec {
        match self {
            Self::Postgres => POSTGRES_SPEC,
            Self::Sqls => SQLS_SPEC,
        }
    }

    pub fn command(self) -> &'static str {
        self.spec().command
    }
}

/// True for the SQL language identifier and its project-file aliases.
pub fn is_sql_language(language: &str) -> bool {
    matches!(
        language.trim().to_ascii_lowercase().as_str(),
        "sql" | "pgsql" | "psql"
    )
}

fn has_extension(path: &Path, extension: &str) -> bool {
    path.extension()
        .and_then(|value| value.to_str())
        .is_some_and(|value| value.eq_ignore_ascii_case(extension))
}

fn is_postgres_project(file_path: Option<&Path>, workspace_root: Option<&Path>) -> bool {
    if file_path.is_some_and(|path| {
        has_extension(path, "pgsql") || has_extension(path, "psql")
    }) {
        return true;
    }
    workspace_root.is_some_and(|root| {
        POSTGRES_CONFIG_FILES
            .iter()
            .any(|config| root.join(config).is_file())
    })
}

fn has_sqls_workspace_config(workspace_root: Option<&Path>) -> bool {
    workspace_root.is_some_and(|root| root.join(SQLS_CONFIG_FILE).is_file())
}

fn choose(
    postgres_project: bool,
    sqls_configured: bool,
    has_postgres_bin: bool,
    has_sqls_bin: bool,
) -> Option<SqlBackendChoice> {
    if postgres_project {
        if has_postgres_bin {
            Some(SqlBackendChoice::Postgres)
        } else if has_sqls_bin {
            Some(SqlBackendChoice::Sqls)
        } else {
            None
        }
    } else if sqls_configured {
        if has_sqls_bin {
            Some(SqlBackendChoice::Sqls)
        } else if has_postgres_bin {
            Some(SqlBackendChoice::Postgres)
        } else {
            None
        }
    } else if has_postgres_bin {
        Some(SqlBackendChoice::Postgres)
    } else if has_sqls_bin {
        Some(SqlBackendChoice::Sqls)
    } else {
        None
    }
}

/// Deterministic SQL backend selection from project markers and binary
/// availability. Pure over the workspace — never executes a process and never
/// touches the user home directory; [`select_sql_backend_for_process`] adds
/// the `~/.config/sqls/config.yml` probe.
pub fn select_sql_backend(
    file_path: Option<&Path>,
    workspace_root: Option<&Path>,
    has_postgres_bin: bool,
    has_sqls_bin: bool,
) -> Option<SqlBackendChoice> {
    select_sql_backend_with_user_config(
        file_path,
        workspace_root,
        has_postgres_bin,
        has_sqls_bin,
        false,
    )
}

/// Pure core with an explicit home directory for the
/// `~/.config/sqls/config.yml` probe.
pub fn select_sql_backend_with_home(
    file_path: Option<&Path>,
    workspace_root: Option<&Path>,
    has_postgres_bin: bool,
    has_sqls_bin: bool,
    home: Option<&Path>,
) -> Option<SqlBackendChoice> {
    let has_user_sqls_config = home.is_some_and(|home| {
        home.join(".config").join("sqls").join("config.yml").is_file()
    });
    select_sql_backend_with_user_config(
        file_path,
        workspace_root,
        has_postgres_bin,
        has_sqls_bin,
        has_user_sqls_config,
    )
}

/// Production entry point: selection including the process user's
/// `~/.config/sqls/config.yml`.
pub fn select_sql_backend_for_process(
    file_path: Option<&Path>,
    workspace_root: Option<&Path>,
    has_postgres_bin: bool,
    has_sqls_bin: bool,
) -> Option<SqlBackendChoice> {
    let home = std::env::var_os("HOME")
        .or_else(|| std::env::var_os("USERPROFILE"))
        .map(std::path::PathBuf::from)
        .filter(|path| path.is_absolute());
    select_sql_backend_with_home(
        file_path,
        workspace_root,
        has_postgres_bin,
        has_sqls_bin,
        home.as_deref(),
    )
}

/// Testable core of [`select_sql_backend`] with the user-level sqls config
/// probe supplied explicitly.
pub fn select_sql_backend_with_user_config(
    file_path: Option<&Path>,
    workspace_root: Option<&Path>,
    has_postgres_bin: bool,
    has_sqls_bin: bool,
    has_user_sqls_config: bool,
) -> Option<SqlBackendChoice> {
    let postgres_project = is_postgres_project(file_path, workspace_root);
    let sqls_configured =
        has_sqls_workspace_config(workspace_root) || has_user_sqls_config;
    choose(
        postgres_project,
        sqls_configured,
        has_postgres_bin,
        has_sqls_bin,
    )
}

/// Exact argv for `sqls`. `sqls` reads stdio by default, so no stdio flag is
/// ever added; a workspace `sqls.yml` is passed via `-config`.
pub fn sqls_args(workspace_root: Option<&Path>) -> Vec<String> {
    let Some(config) = workspace_root.map(|root| root.join(SQLS_CONFIG_FILE)) else {
        return Vec::new();
    };
    if config.is_file() {
        vec![
            "-config".to_owned(),
            config.to_string_lossy().into_owned(),
        ]
    } else {
        Vec::new()
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn sqls_never_receives_a_stdio_flag() {
        for argument in SQLS_SPEC.args {
            assert_ne!(*argument, "--stdio");
            assert_ne!(*argument, "-stdio");
        }
    }
}
