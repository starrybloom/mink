//! Roslyn launch command resolution.
//!
//! Resolves the executable and stdio arguments for
//! `Microsoft.CodeAnalysis.LanguageServer`.

use std::path::{Path, PathBuf};

use super::capabilities::roslyn_log_dir;
pub use super::spec::{ROSLYN_EXECUTABLE, ROSLYN_SHIM, SPEC};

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
/// project discovery disabled and no bundled Roslyn directory.
pub fn resolve_command() -> Result<RoslynCommand, String> {
    resolve_command_with(&roslyn_log_dir(), false, None)
}

/// Resolve the Roslyn command using the process environment, an explicit log
/// directory / project auto-load setting, and an optional bundled Roslyn
/// directory (searched first, so a shipped app never depends on a user-local
/// install).
pub fn resolve_command_with(
    log_dir: &Path,
    auto_load_projects: bool,
    roslyn_dir: Option<&Path>,
) -> Result<RoslynCommand, String> {
    let env = ResolveEnv::from_process();
    resolve_command_in(&env, log_dir, auto_load_projects, roslyn_dir)
}

// exposed for integration tests
pub fn resolve_command_in(
    env: &ResolveEnv,
    log_dir: &Path,
    auto_load_projects: bool,
    roslyn_dir: Option<&Path>,
) -> Result<RoslynCommand, String> {
    let program = resolve_program(env, roslyn_dir).ok_or_else(|| {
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
// exposed for integration tests
pub struct ResolveEnv {
    pub path_dirs: Vec<PathBuf>,
    pub home: Option<PathBuf>,
    pub nuget_packages: Option<PathBuf>,
    pub rid: String,
    pub platform_arch: String,
    pub exe_suffix: String,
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

// exposed for integration tests
pub fn platform_for(os: &str) -> &'static str {
    match os {
        "macos" => "darwin",
        "windows" => "win",
        _ => "linux",
    }
}

// exposed for integration tests
pub fn arch_for(arch: &str) -> &'static str {
    match arch {
        "aarch64" => "arm64",
        _ => "x64",
    }
}

// exposed for integration tests
pub fn rid_for(os: &str, arch: &str) -> &'static str {
    match (os, arch) {
        ("macos", "aarch64") => "osx-arm64",
        ("macos", _) => "osx-x64",
        ("windows", "aarch64") => "win-arm64",
        ("windows", _) => "win-x64",
        (_, "aarch64") => "linux-arm64",
        _ => "linux-x64",
    }
}

// exposed for integration tests
pub fn find_in_path_dirs(env: &ResolveEnv, name: &str) -> Option<PathBuf> {
    let file = env.exe(name);
    env.path_dirs
        .iter()
        .map(|dir| dir.join(&file))
        .find(|candidate| candidate.is_file())
}

// exposed for integration tests
pub fn find_in_net10_tree(base: &Path, env: &ResolveEnv, name: &str) -> Option<PathBuf> {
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

// exposed for integration tests
pub fn find_in_nuget_package(env: &ResolveEnv, name: &str) -> Option<PathBuf> {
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
/// 0. the directory bundled inside the app (if supplied);
/// 1. `Microsoft.CodeAnalysis.LanguageServer` (then the `roslyn-language-server`
///    shim) on `PATH`;
/// 2. Mink's provisioned tool directories (`~/.mink/tools/roslyn-language-server*`,
///    including the NuGet `tools/net10.0/<rid>/` layout);
/// 3. the dotnet global tool (`~/.dotnet/tools/roslyn-language-server`);
/// 4. the NuGet global package cache (`microsoft.codeanalysis.languageserver`).
// exposed for integration tests
pub fn resolve_program(env: &ResolveEnv, roslyn_dir: Option<&Path>) -> Option<PathBuf> {
    // 0. Bundled in the app.
    if let Some(path) = roslyn_dir.and_then(|dir| find_in_tool_dir(dir, env)) {
        return Some(path);
    }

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
            if let Some(path) = find_in_tool_dir(tool_dir, env) {
                return Some(path);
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

/// Finds the Roslyn apphost (or shim) directly inside `dir`, then in the NuGet
/// `tools/net10.0/<rid>/` layout beneath it.
fn find_in_tool_dir(dir: &Path, env: &ResolveEnv) -> Option<PathBuf> {
    for name in [ROSLYN_EXECUTABLE, ROSLYN_SHIM] {
        let direct = dir.join(env.exe(name));
        if direct.is_file() {
            return Some(direct);
        }
        if let Some(path) = find_in_net10_tree(dir, env, name) {
            return Some(path);
        }
    }
    None
}

/// Check the same launch candidates as the worker without starting a process.
#[uniffi::export]
pub fn roslyn_available(roslyn_dir: Option<String>) -> bool {
    resolve_program(
        &ResolveEnv::from_process(),
        roslyn_dir.as_deref().map(Path::new),
    )
    .is_some()
}
