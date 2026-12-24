//! Bundled-first companion tool resolution.
//!
//! Lookup order (first existing file wins, nothing is ever executed):
//!
//! 0. `<tools_dir>/<tool_name>/<bin>` then `<tools_dir>/<bin>` (bundled in the
//!    app under `Resources/companion-tools`);
//! 1. `~/.mink/tools/<tool_name>/<bin>` (provisioned by
//!    `scripts/provision-companion-tools.sh`);
//! 2. the process `PATH`.

use std::path::{Path, PathBuf};

/// Environment inputs the resolver probes. Kept explicit so tests never touch
/// the host machine.
#[derive(Debug, Clone)]
pub struct ResolveEnv {
    pub path_dirs: Vec<PathBuf>,
    pub home: Option<PathBuf>,
    pub exe_suffix: String,
}

impl Default for ResolveEnv {
    fn default() -> Self {
        Self::from_process()
    }
}

impl ResolveEnv {
    pub fn from_process() -> Self {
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
        Self {
            path_dirs,
            home,
            exe_suffix: std::env::consts::EXE_SUFFIX.to_string(),
        }
    }

    pub fn new(
        path_dirs: Vec<PathBuf>,
        home: Option<PathBuf>,
        exe_suffix: impl Into<String>,
    ) -> Self {
        Self {
            path_dirs,
            home,
            exe_suffix: exe_suffix.into(),
        }
    }

    pub fn exe(&self, name: &str) -> String {
        if self.exe_suffix.is_empty() || name.ends_with(&self.exe_suffix) {
            name.to_string()
        } else {
            format!("{name}{}", self.exe_suffix)
        }
    }
}

/// Pure, zero-spawn resolver for companion language-server tools.
#[derive(Debug, Clone, Default)]
pub struct ToolResolver {
    env: ResolveEnv,
}

impl ToolResolver {
    pub fn new() -> Self {
        Self::with_env(ResolveEnv::from_process())
    }

    pub fn with_env(env: ResolveEnv) -> Self {
        Self { env }
    }

    pub fn env(&self) -> &ResolveEnv {
        &self.env
    }

    /// Resolve the executable for `bin` belonging to `tool_name`.
    pub fn resolve(
        &self,
        tool_name: &str,
        bin: &str,
        tools_dir: Option<&Path>,
    ) -> Option<PathBuf> {
        let file = self.env.exe(bin);

        // 0. Bundled inside the app: <tools_dir>/<tool_name>/<bin> and
        //    <tools_dir>/<bin>.
        if let Some(dir) = tools_dir {
            let candidates = [
                dir.join(tool_name).join(&file),
                dir.join(&file),
            ];
            if let Some(candidate) = candidates.into_iter().find(|path| path.is_file()) {
                return Some(candidate);
            }
        }

        // 1. Mink's provisioned tool directory: ~/.mink/tools/<tool_name>/<bin>.
        if let Some(home) = &self.env.home {
            let candidate = home
                .join(".mink")
                .join("tools")
                .join(tool_name)
                .join(&file);
            if candidate.is_file() {
                return Some(candidate);
            }
        }

        // 2. PATH fallback.
        self.env
            .path_dirs
            .iter()
            .map(|dir| dir.join(&file))
            .find(|candidate| candidate.is_file())
    }

    /// Availability probe: the same lookup as [`Self::resolve`], without
    /// spawning or executing anything.
    pub fn available(&self, tool_name: &str, bin: &str, tools_dir: Option<&Path>) -> bool {
        self.resolve(tool_name, bin, tools_dir).is_some()
    }
}
