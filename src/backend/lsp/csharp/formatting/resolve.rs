//! CSharpier launch command resolution.
//!
//! Mirrors [`crate::csharp::resolver`]: the lookup order is explicit/bundled
//! directory, `PATH`, Mink's provisioned tool directories (`~/.mink/tools`),
//! and the global .NET tool shim (`~/.dotnet/tools`). When no `csharpier`
//! launcher exists, a `dotnet` executable is used as `dotnet csharpier ...`,
//! which supports projects with a local .NET tool manifest.

use std::path::{Path, PathBuf};

use super::types::FormatError;
use crate::csharp::resolver::{ResolveEnv, arch_for, find_in_path_dirs, platform_for, rid_for};

pub const CSHARPIER_EXECUTABLE: &str = "csharpier";
pub const CSHARPIER_SHIM: &str = "dotnet-csharpier";
pub const DOTNET_EXECUTABLE: &str = "dotnet";

/// Resolved CSharpier launch command: executable path plus stdin-format args.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct FormatCommand {
    pub program: PathBuf,
    pub args: Vec<String>,
}

/// Exact argv for one stdin→stdout format request.
///
/// Verified against CSharpier 1.3.0: `csharpier format --write-stdout
/// --stdin-path <path>` formats the piped stdin and writes only to stdout, and
/// the stdin path supplies document context without reading or writing that
/// file. `via_dotnet` prefixes the tool name for `dotnet csharpier ...`.
pub fn format_args(stdin_path: &Path, via_dotnet: bool) -> Vec<String> {
    let mut args = Vec::with_capacity(5 + usize::from(via_dotnet));
    if via_dotnet {
        args.push(CSHARPIER_EXECUTABLE.to_string());
    }
    args.push("format".to_string());
    args.push("--write-stdout".to_string());
    args.push("--stdin-path".to_string());
    args.push(stdin_path.to_string_lossy().into_owned());
    args
}

/// Resolve the CSharpier command using the process environment and an
/// optional bundled/explicit CSharpier directory.
pub fn resolve_command(
    document: &Path,
    formatter_dir: Option<&Path>,
) -> Result<FormatCommand, FormatError> {
    resolve_command_in(&process_env(), formatter_dir, document)
}

/// Resolve the CSharpier command using `env`, an optional bundled/explicit
/// directory (searched first), and the document path supplied to stdin.
// exposed for integration tests
pub fn resolve_command_in(
    env: &ResolveEnv,
    formatter_dir: Option<&Path>,
    document: &Path,
) -> Result<FormatCommand, FormatError> {
    if let Some(program) = resolve_program(env, formatter_dir) {
        return Ok(FormatCommand {
            program,
            args: format_args(document, false),
        });
    }
    if let Some(program) = resolve_dotnet(env) {
        return Ok(FormatCommand {
            program,
            args: format_args(document, true),
        });
    }
    Err(FormatError::MissingFormatter {
        message: format!(
            "CSharpier is not installed; install it with `dotnet tool install -g csharpier`, \
             add the `{CSHARPIER_EXECUTABLE}` launcher to PATH, or place it in ~/.mink/tools"
        ),
    })
}

/// Resolve a CSharpier launcher in priority order:
/// 0. the bundled/explicit directory (if supplied);
/// 1. a `csharpier` (then `dotnet-csharpier`) launcher on `PATH`;
/// 2. Mink's provisioned tool directories (`~/.mink/tools/csharpier*`);
/// 3. the dotnet global tool shim (`~/.dotnet/tools/csharpier`).
// exposed for integration tests
pub fn resolve_program(env: &ResolveEnv, formatter_dir: Option<&Path>) -> Option<PathBuf> {
    // 0. Bundled in the app or supplied explicitly.
    if let Some(path) = formatter_dir.and_then(|dir| find_in_tool_dir(dir, env)) {
        return Some(path);
    }

    // 1. PATH.
    for name in [CSHARPIER_EXECUTABLE, CSHARPIER_SHIM] {
        if let Some(path) = find_in_path_dirs(env, name) {
            return Some(path);
        }
    }

    if let Some(home) = env.home.as_ref() {
        // 2. Mink tool directories.
        let tool_dirs = [
            home.join(".mink/tools/csharpier"),
            home.join(format!(".mink/tools/csharpier-{}", env.platform_arch)),
        ];
        for tool_dir in &tool_dirs {
            if let Some(path) = find_in_tool_dir(tool_dir, env) {
                return Some(path);
            }
        }

        // 3. Global .NET tool shim.
        let dotnet_tools = home.join(".dotnet").join("tools");
        for name in [CSHARPIER_EXECUTABLE, CSHARPIER_SHIM] {
            let candidate = dotnet_tools.join(exe_name(env, name));
            if candidate.is_file() {
                return Some(candidate);
            }
        }
    }

    None
}

/// Resolve `dotnet` for the `dotnet csharpier ...` fallback (local tool
/// manifests and installs whose shim is not on PATH).
fn resolve_dotnet(env: &ResolveEnv) -> Option<PathBuf> {
    if let Some(path) = find_in_path_dirs(env, DOTNET_EXECUTABLE) {
        return Some(path);
    }
    if let Some(home) = env.home.as_ref() {
        let candidate = home.join(".dotnet").join(exe_name(env, DOTNET_EXECUTABLE));
        if candidate.is_file() {
            return Some(candidate);
        }
    }
    None
}

fn find_in_tool_dir(dir: &Path, env: &ResolveEnv) -> Option<PathBuf> {
    [CSHARPIER_EXECUTABLE, CSHARPIER_SHIM]
        .into_iter()
        .map(|name| dir.join(exe_name(env, name)))
        .find(|candidate| candidate.is_file())
}

fn exe_name(env: &ResolveEnv, name: &str) -> String {
    if env.exe_suffix.is_empty() || name.ends_with(&env.exe_suffix) {
        name.to_string()
    } else {
        format!("{name}{}", env.exe_suffix)
    }
}

fn process_env() -> ResolveEnv {
    let path_dirs = std::env::var_os("PATH")
        .map(|path| {
            std::env::split_paths(&path)
                .filter(|dir| dir.is_absolute())
                .collect()
        })
        .unwrap_or_default();
    let home = std::env::var_os("HOME")
        .or_else(|| std::env::var_os("USERPROFILE"))
        .map(PathBuf::from)
        .filter(|path| path.is_absolute());
    let nuget_packages = std::env::var_os("NUGET_PACKAGES")
        .map(PathBuf::from)
        .filter(|path| path.is_absolute())
        .or_else(|| {
            home.as_ref()
                .map(|home| home.join(".nuget").join("packages"))
        });
    ResolveEnv {
        path_dirs,
        home,
        nuget_packages,
        rid: rid_for(std::env::consts::OS, std::env::consts::ARCH).to_string(),
        platform_arch: format!(
            "{}-{}",
            platform_for(std::env::consts::OS),
            arch_for(std::env::consts::ARCH)
        ),
        exe_suffix: std::env::consts::EXE_SUFFIX.to_string(),
    }
}
