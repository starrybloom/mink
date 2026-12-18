//! C# language server descriptor and Roslyn launch command resolution.
//!
//! The official Roslyn language server is
//! `Microsoft.CodeAnalysis.LanguageServer`, a .NET tool speaking LSP over
//! stdio. It takes no `initializationOptions`, supports incremental sync and
//! both push and pull diagnostics.

use std::path::{Path, PathBuf};

use crate::ServerSpec;
use crate::roslyn::capabilities::roslyn_log_dir;

pub const ROSLYN_EXECUTABLE: &str = "Microsoft.CodeAnalysis.LanguageServer";
pub const ROSLYN_SHIM: &str = "roslyn-language-server";

pub const SPEC: ServerSpec = ServerSpec {
    language: "csharp",
    command: ROSLYN_EXECUTABLE,
    args: &["--stdio"],
};

/// Resolved Roslyn launch command: executable path plus stdio arguments.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct RoslynCommand {
    pub program: PathBuf,
    pub args: Vec<String>,
}

/// Arguments for `Microsoft.CodeAnalysis.LanguageServer` over stdio. Logs are
/// redirected into Mink's private state directory so user repositories stay
/// clean. `--autoLoadProjects` lets Roslyn discover solutions/projects under
/// the workspace root instead of an explicit `solution/open`.
pub fn roslyn_args(log_dir: &Path, auto_load_projects: bool) -> Vec<String> {
    let mut args = vec![
        "--stdio".to_string(),
        "--logLevel".to_string(),
        "Warning".to_string(),
        "--telemetryLevel".to_string(),
        "off".to_string(),
        "--extensionLogDirectory".to_string(),
        log_dir.to_string_lossy().into_owned(),
        "--clientProcessId".to_string(),
        std::process::id().to_string(),
    ];
    if auto_load_projects {
        args.push("--autoLoadProjects".to_string());
    }
    args
}

/// Resolve the Roslyn command using the process environment, with automatic
/// project discovery disabled.
pub fn resolve_command() -> Result<RoslynCommand, String> {
    resolve_command_with(&roslyn_log_dir(), false)
}

/// Resolve the Roslyn command using the process environment and an explicit
/// log directory / project auto-load setting.
pub fn resolve_command_with(
    log_dir: &Path,
    auto_load_projects: bool,
) -> Result<RoslynCommand, String> {
    let env = ResolveEnv::from_process();
    resolve_command_in(&env, log_dir, auto_load_projects)
}

fn resolve_command_in(
    env: &ResolveEnv,
    log_dir: &Path,
    auto_load_projects: bool,
) -> Result<RoslynCommand, String> {
    let program = resolve_program(env).ok_or_else(|| {
        format!(
            "Roslyn language server is not installed; add {ROSLYN_EXECUTABLE} to PATH or install \
             the roslyn-language-server .NET tool (and the .NET 10+ runtime)"
        )
    })?;
    Ok(RoslynCommand {
        program,
        args: roslyn_args(log_dir, auto_load_projects),
    })
}

/// Inputs the resolver probes, separated so unit tests can exercise every
/// lookup order without touching the host machine.
#[derive(Debug, Clone)]
struct ResolveEnv {
    path_dirs: Vec<PathBuf>,
    home: Option<PathBuf>,
    nuget_packages: Option<PathBuf>,
    rid: String,
    platform_arch: String,
    exe_suffix: String,
}

impl ResolveEnv {
    fn from_process() -> Self {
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
        Self {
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

    fn exe(&self, name: &str) -> String {
        if self.exe_suffix.is_empty() || name.ends_with(&self.exe_suffix) {
            name.to_string()
        } else {
            format!("{name}{}", self.exe_suffix)
        }
    }
}

fn platform_for(os: &str) -> &'static str {
    match os {
        "macos" => "darwin",
        "windows" => "win",
        _ => "linux",
    }
}

fn arch_for(arch: &str) -> &'static str {
    match arch {
        "aarch64" => "arm64",
        _ => "x64",
    }
}

fn rid_for(os: &str, arch: &str) -> &'static str {
    match (os, arch) {
        ("macos", "aarch64") => "osx-arm64",
        ("macos", _) => "osx-x64",
        ("windows", "aarch64") => "win-arm64",
        ("windows", _) => "win-x64",
        (_, "aarch64") => "linux-arm64",
        _ => "linux-x64",
    }
}

fn find_in_path_dirs(env: &ResolveEnv, name: &str) -> Option<PathBuf> {
    let file = env.exe(name);
    env.path_dirs
        .iter()
        .map(|dir| dir.join(&file))
        .find(|candidate| candidate.is_file())
}

fn find_in_net10_tree(base: &Path, env: &ResolveEnv, name: &str) -> Option<PathBuf> {
    let file = env.exe(name);
    let net10 = base.join("tools").join("net10.0");
    let candidates = [net10.join(&env.rid).join(&file), net10.join(&file)];
    if let Some(candidate) = candidates.into_iter().find(|candidate| candidate.is_file()) {
        return Some(candidate);
    }
    let mut children: Vec<PathBuf> = std::fs::read_dir(&net10)
        .ok()?
        .flatten()
        .map(|entry| entry.path())
        .collect();
    children.sort();
    children
        .into_iter()
        .map(|child| child.join(&file))
        .find(|candidate| candidate.is_file())
}

fn find_in_nuget_package(env: &ResolveEnv, name: &str) -> Option<PathBuf> {
    let root = env
        .nuget_packages
        .as_ref()?
        .join("microsoft.codeanalysis.languageserver");
    let mut versions: Vec<PathBuf> = std::fs::read_dir(&root)
        .ok()?
        .flatten()
        .map(|entry| entry.path())
        .collect();
    versions.sort();
    versions.reverse();
    versions
        .into_iter()
        .find_map(|version| find_in_net10_tree(&version, env, name))
}

/// Resolve the executable in priority order:
/// 1. `Microsoft.CodeAnalysis.LanguageServer` (then the `roslyn-language-server`
///    shim) on `PATH`;
/// 2. Mink's provisioned tool directories (`~/.mink/tools/roslyn-language-server*`,
///    including the NuGet `tools/net10.0/<rid>/` layout);
/// 3. the dotnet global tool (`~/.dotnet/tools/roslyn-language-server`);
/// 4. the NuGet global package cache (`microsoft.codeanalysis.languageserver`).
fn resolve_program(env: &ResolveEnv) -> Option<PathBuf> {
    // 1. PATH.
    for name in [ROSLYN_EXECUTABLE, ROSLYN_SHIM] {
        if let Some(path) = find_in_path_dirs(env, name) {
            return Some(path);
        }
    }

    if let Some(home) = env.home.as_ref() {
        // 2. Mink tool directories: direct distribution and NuGet tools layout.
        let tool_dirs = [
            home.join(".mink/tools/roslyn-language-server"),
            home.join(format!(
                ".mink/tools/roslyn-language-server-{}",
                env.platform_arch
            )),
        ];
        for tool_dir in &tool_dirs {
            for name in [ROSLYN_EXECUTABLE, ROSLYN_SHIM] {
                let direct = tool_dir.join(env.exe(name));
                if direct.is_file() {
                    return Some(direct);
                }
                if let Some(path) = find_in_net10_tree(tool_dir, env, name) {
                    return Some(path);
                }
            }
        }

        // 3. Global .NET tool shim.
        let dotnet_tools = home.join(".dotnet").join("tools");
        for name in [ROSLYN_SHIM, ROSLYN_EXECUTABLE] {
            let candidate = dotnet_tools.join(env.exe(name));
            if candidate.is_file() {
                return Some(candidate);
            }
        }
    }

    // 4. NuGet global package cache.
    for name in [ROSLYN_EXECUTABLE, ROSLYN_SHIM] {
        if let Some(path) = find_in_nuget_package(env, name) {
            return Some(path);
        }
    }

    None
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::fs;
    use std::sync::atomic::{AtomicU64, Ordering};
    use std::time::{SystemTime, UNIX_EPOCH};

    static NEXT_ID: AtomicU64 = AtomicU64::new(0);

    struct TempTree {
        root: PathBuf,
    }

    impl TempTree {
        fn new(label: &str) -> Self {
            let nonce = NEXT_ID.fetch_add(1, Ordering::Relaxed);
            let nanos = SystemTime::now()
                .duration_since(UNIX_EPOCH)
                .map(|duration| duration.as_nanos())
                .unwrap_or(0);
            let root = std::env::temp_dir().join(format!(
                "mink-lsp-csharp-{label}-{}-{nanos}-{nonce}",
                std::process::id()
            ));
            fs::create_dir_all(&root).unwrap();
            Self { root }
        }

        fn file(&self, relative: &str) -> PathBuf {
            let path = self.root.join(relative);
            if let Some(parent) = path.parent() {
                fs::create_dir_all(parent).unwrap();
            }
            fs::write(&path, b"#!/bin/sh\n").unwrap();
            path
        }
    }

    impl Drop for TempTree {
        fn drop(&mut self) {
            let _ = fs::remove_dir_all(&self.root);
        }
    }

    fn env(path_dirs: Vec<PathBuf>, home: Option<PathBuf>) -> ResolveEnv {
        ResolveEnv {
            path_dirs,
            home: home.clone(),
            nuget_packages: home.map(|home| home.join(".nuget/packages")),
            rid: "osx-arm64".to_string(),
            platform_arch: "darwin-arm64".to_string(),
            exe_suffix: String::new(),
        }
    }

    #[test]
    fn resolver_prefers_path_over_installed_locations() {
        let tree = TempTree::new("path");
        let path_dir = tree.root.join("bin");
        let path_exe = tree.file("bin/Microsoft.CodeAnalysis.LanguageServer");
        let home = tree.root.join("home");
        tree.file("home/.mink/tools/roslyn-language-server/Microsoft.CodeAnalysis.LanguageServer");
        let resolved = resolve_program(&env(vec![path_dir], Some(home))).unwrap();
        assert_eq!(resolved, path_exe);
    }

    #[test]
    fn resolver_finds_mink_provisioned_net10_layout() {
        let tree = TempTree::new("mink-tools");
        let home = tree.root.join("home");
        let expected = tree.file(
            "home/.mink/tools/roslyn-language-server/tools/net10.0/osx-arm64/\
             Microsoft.CodeAnalysis.LanguageServer",
        );
        assert_eq!(
            resolve_program(&env(Vec::new(), Some(home))).unwrap(),
            expected
        );
    }

    #[test]
    fn resolver_falls_back_to_dotnet_global_tool_shim() {
        let tree = TempTree::new("dotnet-tool");
        let home = tree.root.join("home");
        let expected = tree.file("home/.dotnet/tools/roslyn-language-server");
        assert_eq!(
            resolve_program(&env(Vec::new(), Some(home))).unwrap(),
            expected
        );
    }

    #[test]
    fn resolver_finds_nuget_package_layout() {
        let tree = TempTree::new("nuget");
        let home = tree.root.join("home");
        let expected = tree.file(
            "home/.nuget/packages/microsoft.codeanalysis.languageserver/5.11.0/\
             tools/net10.0/osx-arm64/Microsoft.CodeAnalysis.LanguageServer",
        );
        assert_eq!(
            resolve_program(&env(Vec::new(), Some(home))).unwrap(),
            expected
        );
    }

    #[test]
    fn resolver_returns_none_when_nothing_is_installed() {
        let tree = TempTree::new("missing");
        let empty_path = tree.root.join("empty-bin");
        fs::create_dir_all(&empty_path).unwrap();
        assert_eq!(
            resolve_program(&env(vec![empty_path], Some(tree.root.join("empty-home")))),
            None
        );
        assert_eq!(resolve_program(&env(Vec::new(), None)), None);
    }

    #[test]
    fn roslyn_args_match_the_stdio_server_cli() {
        let log_dir = Path::new("/tmp/mink-roslyn-logs");
        let args = roslyn_args(log_dir, false);
        assert_eq!(args[0], "--stdio");
        assert!(
            args.windows(2)
                .any(|pair| pair == ["--logLevel", "Warning"])
        );
        assert!(
            args.windows(2)
                .any(|pair| pair == ["--telemetryLevel", "off"])
        );
        assert!(args.windows(2).any(|pair| {
            pair[0] == "--extensionLogDirectory" && pair[1] == "/tmp/mink-roslyn-logs"
        }));
        assert!(args.windows(2).any(|pair| {
            pair[0] == "--clientProcessId" && pair[1] == std::process::id().to_string()
        }));
        assert!(!args.iter().any(|arg| arg == "--autoLoadProjects"));

        let auto = roslyn_args(log_dir, true);
        assert!(auto.iter().any(|arg| arg == "--autoLoadProjects"));
    }

    #[test]
    fn resolved_command_carries_program_and_args() {
        let tree = TempTree::new("command");
        let home = tree.root.join("home");
        let expected = tree.file("home/.dotnet/tools/roslyn-language-server");
        let command =
            resolve_command_in(&env(Vec::new(), Some(home)), Path::new("/tmp/logs"), true).unwrap();
        assert_eq!(command.program, expected);
        assert_eq!(command.args[0], "--stdio");
        assert!(command.args.iter().any(|arg| arg == "--autoLoadProjects"));

        let error =
            resolve_command_in(&env(Vec::new(), None), Path::new("/tmp/logs"), false).unwrap_err();
        assert!(error.contains(ROSLYN_EXECUTABLE), "{error}");
    }

    #[test]
    fn spec_describes_the_roslyn_stdio_server() {
        assert_eq!(SPEC.language, "csharp");
        assert_eq!(SPEC.command, "Microsoft.CodeAnalysis.LanguageServer");
        assert_eq!(SPEC.args, &["--stdio"]);
    }
}
