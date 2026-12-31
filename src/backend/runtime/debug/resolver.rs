//! Bundled-first resolution and `--version` probing for netcoredbg and the
//! Hot Reload helper directory.
//!
//! Resolution order for netcoredbg:
//!   1. explicit bundled directory (`bundled_dir/netcoredbg`)
//!   2. executable-relative `Contents/Resources/netcoredbg` or SwiftPM
//!      `mink-native_MinkFeatures.bundle` copies
//!   3. `NETCOREDBG_PATH` (file or directory)
//!   4. `PATH`
//!   5. `~/.mink/tools/netcoredbg/netcoredbg`
//!
//! Hot Reload helpers use the same bundled-first order and require both
//! `MinkHotReloadHook.dll` and `MinkHotReloadDelta.dll`.

use std::fs::{File, OpenOptions};
use std::io::Read;
use std::path::{Path, PathBuf};
use std::process::{Child, Command, Stdio};
use std::sync::atomic::{AtomicU64, Ordering};
use std::thread;
use std::time::{Duration, Instant};

use crate::capability::{STATE_AVAILABLE, STATE_FAILED, STATE_INCOMPATIBLE, STATE_MISSING};
use crate::debug::model::DebugAdapterResolution;

pub const NETCOREDBG_ENV: &str = "NETCOREDBG_PATH";
pub const HOT_RELOAD_ENV: &str = "MINK_HOT_RELOAD_DIR";
pub const HOT_RELOAD_HOOK_DLL: &str = "MinkHotReloadHook.dll";
pub const HOT_RELOAD_DELTA_DLL: &str = "MinkHotReloadDelta.dll";

/// Upper bound for the netcoredbg `--version` probe.
pub const PROBE_TIMEOUT: Duration = Duration::from_secs(5);
const POLL_INTERVAL: Duration = Duration::from_millis(10);
const MINIMUM_NETCOREDBG_MAJOR: u32 = 3;

const SOURCE_BUNDLED: &str = "bundled";
const SOURCE_EXECUTABLE_RELATIVE: &str = "executable-relative";
const SOURCE_ENV: &str = "env";
const SOURCE_PATH: &str = "path";
const SOURCE_CACHE: &str = "cache";
const SOURCE_NONE: &str = "none";

const RECOVERY_HINT: &str =
    "Bundle the debugger with ./scripts/provision-netcoredbg.sh or set NETCOREDBG_PATH.";

/// Filesystem and environment inputs used for debugger resolution.
/// [`resolve_debugger`] fills these from the real process environment; tests
/// and callers with explicit bundled directories can construct it directly.
#[derive(Debug, Clone, Default)]
pub struct ResolverPaths {
    pub bundled_debugger_dir: Option<PathBuf>,
    pub bundled_hot_reload_dir: Option<PathBuf>,
    pub executable_dir: Option<PathBuf>,
    pub env_debugger_path: Option<PathBuf>,
    pub env_hot_reload_dir: Option<PathBuf>,
    pub path_dirs: Vec<PathBuf>,
    pub home_dir: Option<PathBuf>,
}

/// Resolves the debugger and Hot Reload helpers using the current process
/// environment and probes `netcoredbg --version`.
pub fn resolve_debugger(
    bundled_debugger_dir: Option<&Path>,
    bundled_hot_reload_dir: Option<&Path>,
) -> DebugAdapterResolution {
    let paths = default_paths(bundled_debugger_dir, bundled_hot_reload_dir);
    resolve_debugger_in(&paths, PROBE_TIMEOUT)
}

/// Resolves the debugger and Hot Reload helpers from explicit inputs.
pub fn resolve_debugger_in(
    paths: &ResolverPaths,
    probe_timeout: Duration,
) -> DebugAdapterResolution {
    let hot_reload_dir = resolve_hot_reload_dir_in(paths)
        .map(|dir| dir.to_string_lossy().into_owned());
    let Some((program_path, source)) = first_existing_debugger(paths) else {
        return DebugAdapterResolution {
            available: false,
            program_path: None,
            source: SOURCE_NONE.to_string(),
            version: None,
            hot_reload_dir,
            state: STATE_MISSING.to_string(),
            message: format!("netcoredbg was not found. {RECOVERY_HINT}"),
        };
    };
    let outcome = run_version_probe(&program_path, probe_timeout);
    classify_probe(&program_path, source, outcome, hot_reload_dir)
}

/// Resolves the Hot Reload helper directory from the current process
/// environment.
pub fn resolve_hot_reload_dir(bundled_hot_reload_dir: Option<&Path>) -> Option<PathBuf> {
    let paths = default_paths(None, bundled_hot_reload_dir);
    resolve_hot_reload_dir_in(&paths)
}

/// Resolves the Hot Reload helper directory from explicit inputs.
pub fn resolve_hot_reload_dir_in(paths: &ResolverPaths) -> Option<PathBuf> {
    if let Some(dir) = &paths.bundled_hot_reload_dir
        && has_hot_reload_helpers(dir)
    {
        return Some(dir.clone());
    }
    if let Some(exe_dir) = &paths.executable_dir {
        let resource_dir = exe_dir.parent().map(|parent| parent.join("Resources/hot-reload"));
        for candidate in [
            resource_dir,
            Some(exe_dir.join("mink-native_MinkFeatures.bundle/Contents/Resources/hot-reload")),
            Some(exe_dir.join("mink-native_MinkFeatures.bundle/hot-reload")),
            Some(exe_dir.join("Contents/Resources/hot-reload")),
        ]
        .into_iter()
        .flatten()
        {
            if has_hot_reload_helpers(&candidate) {
                return Some(candidate);
            }
        }
    }
    if let Some(dir) = &paths.env_hot_reload_dir
        && has_hot_reload_helpers(dir)
    {
        return Some(dir.clone());
    }
    if let Some(home) = &paths.home_dir {
        let candidate = home.join(".mink/tools/hot-reload");
        if has_hot_reload_helpers(&candidate) {
            return Some(candidate);
        }
    }
    None
}

fn has_hot_reload_helpers(dir: &Path) -> bool {
    dir.join(HOT_RELOAD_HOOK_DLL).is_file() && dir.join(HOT_RELOAD_DELTA_DLL).is_file()
}

fn netcoredbg_executable_name() -> &'static str {
    if cfg!(windows) {
        "netcoredbg.exe"
    } else {
        "netcoredbg"
    }
}

fn find_in_dir(dir: &Path, executable_name: &str) -> Option<PathBuf> {
    if dir.is_file() {
        return Some(dir.to_path_buf());
    }
    let candidate = dir.join(executable_name);
    if candidate.is_file() {
        Some(candidate)
    } else {
        None
    }
}

fn first_existing_debugger(paths: &ResolverPaths) -> Option<(PathBuf, &'static str)> {
    let executable_name = netcoredbg_executable_name();
    if let Some(dir) = &paths.bundled_debugger_dir
        && let Some(path) = find_in_dir(dir, executable_name)
    {
        return Some((path, SOURCE_BUNDLED));
    }
    if let Some(exe_dir) = &paths.executable_dir {
        let resource_dir = exe_dir.parent().map(|parent| parent.join("Resources/netcoredbg"));
        for candidate in [
            resource_dir,
            Some(exe_dir.join("mink-native_MinkFeatures.bundle/Contents/Resources/netcoredbg")),
            Some(exe_dir.join("mink-native_MinkFeatures.bundle/netcoredbg")),
            Some(exe_dir.join("Contents/Resources/netcoredbg")),
        ]
        .into_iter()
        .flatten()
        {
            if let Some(path) = find_in_dir(&candidate, executable_name) {
                return Some((path, SOURCE_EXECUTABLE_RELATIVE));
            }
        }
    }
    if let Some(env_path) = &paths.env_debugger_path
        && let Some(path) = find_in_dir(env_path, executable_name)
    {
        return Some((path, SOURCE_ENV));
    }
    for dir in &paths.path_dirs {
        if let Some(path) = find_in_dir(dir, executable_name) {
            return Some((path, SOURCE_PATH));
        }
    }
    if let Some(home) = &paths.home_dir {
        let cache = home.join(".mink/tools/netcoredbg");
        if let Some(path) = find_in_dir(&cache, executable_name) {
            return Some((path, SOURCE_CACHE));
        }
        // Older caches extracted the archive's top-level directory.
        if let Some(path) = find_in_dir(&cache.join("netcoredbg"), executable_name) {
            return Some((path, SOURCE_CACHE));
        }
    }
    None
}

fn default_paths(
    bundled_debugger_dir: Option<&Path>,
    bundled_hot_reload_dir: Option<&Path>,
) -> ResolverPaths {
    let executable_dir = std::env::current_exe()
        .ok()
        .and_then(|path| path.parent().map(Path::to_path_buf));
    let env_debugger_path = std::env::var_os(NETCOREDBG_ENV)
        .filter(|value| !value.is_empty())
        .map(PathBuf::from);
    let env_hot_reload_dir = std::env::var_os(HOT_RELOAD_ENV)
        .filter(|value| !value.is_empty())
        .map(PathBuf::from);
    let path_dirs = std::env::var_os("PATH")
        .map(|value| std::env::split_paths(&value).collect())
        .unwrap_or_default();
    let home_dir = std::env::var_os("HOME")
        .or_else(|| std::env::var_os("USERPROFILE"))
        .filter(|value| !value.is_empty())
        .map(PathBuf::from);
    ResolverPaths {
        bundled_debugger_dir: bundled_debugger_dir.map(Path::to_path_buf),
        bundled_hot_reload_dir: bundled_hot_reload_dir.map(Path::to_path_buf),
        executable_dir,
        env_debugger_path,
        env_hot_reload_dir,
        path_dirs,
        home_dir,
    }
}

enum ProbeOutcome {
    Exited {
        code: Option<i32>,
        stdout: String,
        stderr: String,
    },
    TimedOut,
    NotFound,
    IoError(String),
}

struct OutputFiles {
    stdout_path: PathBuf,
    stderr_path: PathBuf,
}

impl OutputFiles {
    fn create() -> Result<(Self, File, File), String> {
        static NEXT_ID: AtomicU64 = AtomicU64::new(0);
        let dir = std::env::temp_dir();
        let id = NEXT_ID.fetch_add(1, Ordering::Relaxed);
        let nanos = std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)
            .map(|elapsed| elapsed.as_nanos())
            .unwrap_or(0);
        let base = format!("mink-debug-probe-{}-{nanos}-{id}", std::process::id());
        let stdout_path = dir.join(format!("{base}.out"));
        let stderr_path = dir.join(format!("{base}.err"));
        let stdout = create_output_file(&stdout_path)?;
        let stderr = create_output_file(&stderr_path).inspect_err(|_| {
            let _ = std::fs::remove_file(&stdout_path);
        })?;
        Ok((
            Self {
                stdout_path,
                stderr_path,
            },
            stdout,
            stderr,
        ))
    }

    fn read_and_cleanup(&self) -> (String, String) {
        let stdout = read_file_lossy(&self.stdout_path);
        let stderr = read_file_lossy(&self.stderr_path);
        let _ = std::fs::remove_file(&self.stdout_path);
        let _ = std::fs::remove_file(&self.stderr_path);
        (stdout, stderr)
    }
}

impl Drop for OutputFiles {
    fn drop(&mut self) {
        let _ = std::fs::remove_file(&self.stdout_path);
        let _ = std::fs::remove_file(&self.stderr_path);
    }
}

fn create_output_file(path: &Path) -> Result<File, String> {
    OpenOptions::new()
        .read(true)
        .write(true)
        .create_new(true)
        .open(path)
        .map_err(|error| error.to_string())
}

fn read_file_lossy(path: &Path) -> String {
    let mut bytes = Vec::new();
    if let Ok(file) = File::open(path) {
        let _ = file.take(8192).read_to_end(&mut bytes);
    }
    String::from_utf8_lossy(&bytes).into_owned()
}

fn run_version_probe(program: &Path, timeout: Duration) -> ProbeOutcome {
    let (files, stdout, stderr) = match OutputFiles::create() {
        Ok(parts) => parts,
        Err(detail) => return ProbeOutcome::IoError(detail),
    };

    let mut command = Command::new(program);
    command
        .arg("--version")
        .stdin(Stdio::null())
        .stdout(Stdio::from(stdout))
        .stderr(Stdio::from(stderr));
    #[cfg(unix)]
    std::os::unix::process::CommandExt::process_group(&mut command, 0);

    let mut child: Child = match command.spawn() {
        Ok(child) => child,
        Err(error) if error.kind() == std::io::ErrorKind::NotFound => {
            return ProbeOutcome::NotFound;
        }
        Err(error) => return ProbeOutcome::IoError(error.to_string()),
    };

    let deadline = Instant::now() + timeout;
    let status = loop {
        match child.try_wait() {
            Ok(Some(status)) => break Some(status),
            Ok(None) if Instant::now() < deadline => thread::sleep(POLL_INTERVAL),
            _ => {
                #[cfg(unix)]
                unsafe {
                    libc::kill(-(child.id() as i32), libc::SIGKILL);
                }
                let _ = child.kill();
                let _ = child.wait();
                break None;
            }
        }
    };

    let (stdout, stderr) = files.read_and_cleanup();
    match status {
        Some(status) => ProbeOutcome::Exited {
            code: status.code(),
            stdout,
            stderr,
        },
        None => ProbeOutcome::TimedOut,
    }
}

fn classify_probe(
    program: &Path,
    source: &str,
    outcome: ProbeOutcome,
    hot_reload_dir: Option<String>,
) -> DebugAdapterResolution {
    let program_string = program.to_string_lossy().into_owned();
    let failed = |message: String| DebugAdapterResolution {
        available: false,
        program_path: Some(program_string.clone()),
        source: source.to_string(),
        version: None,
        hot_reload_dir: hot_reload_dir.clone(),
        state: STATE_FAILED.to_string(),
        message,
    };
    match outcome {
        ProbeOutcome::NotFound => DebugAdapterResolution {
            available: false,
            program_path: None,
            source: SOURCE_NONE.to_string(),
            version: None,
            hot_reload_dir,
            state: STATE_MISSING.to_string(),
            message: format!("netcoredbg was not found. {RECOVERY_HINT}"),
        },
        ProbeOutcome::TimedOut => failed(format!(
            "The netcoredbg version check timed out for {}. Verify the bundled debugger runs on this machine and re-run ./scripts/provision-netcoredbg.sh.",
            program.display()
        )),
        ProbeOutcome::IoError(detail) => failed(format!(
            "Could not run the debugger at {} ({detail}). Verify it is executable or re-run ./scripts/provision-netcoredbg.sh.",
            program.display()
        )),
        ProbeOutcome::Exited {
            code: Some(0),
            stdout,
            stderr,
        } => {
            let detail = first_line(&stdout).or_else(|| first_line(&stderr));
            if let Some(line) = detail.as_deref()
                && let Some(version) = parse_version_token(line)
                && let Some(major) = parse_major(version)
            {
                if major >= MINIMUM_NETCOREDBG_MAJOR {
                    return DebugAdapterResolution {
                        available: true,
                        program_path: Some(program_string),
                        source: source.to_string(),
                        version: Some(version.to_string()),
                        hot_reload_dir,
                        state: STATE_AVAILABLE.to_string(),
                        message: format!(
                            "netcoredbg {version} is available (source: {source})."
                        ),
                    };
                }
                return DebugAdapterResolution {
                    available: false,
                    program_path: Some(program_string),
                    source: source.to_string(),
                    version: Some(version.to_string()),
                    hot_reload_dir,
                    state: STATE_INCOMPATIBLE.to_string(),
                    message: format!(
                        "netcoredbg {version} at {} is too old; Mink requires netcoredbg 3.x. Bundle 3.2.0-1092 with ./scripts/provision-netcoredbg.sh.",
                        program.display()
                    ),
                };
            }
            let detail = detail.unwrap_or_else(|| "no output".to_string());
            DebugAdapterResolution {
                available: false,
                program_path: Some(program_string),
                source: source.to_string(),
                version: None,
                hot_reload_dir,
                state: STATE_INCOMPATIBLE.to_string(),
                message: format!(
                    "The debugger at {} reported an unrecognized version ({detail}). Replace it with netcoredbg 3.2.0-1092 via ./scripts/provision-netcoredbg.sh.",
                    program.display()
                ),
            }
        }
        ProbeOutcome::Exited {
            code,
            stdout,
            stderr,
        } => {
            let detail = first_line(&stderr)
                .or_else(|| first_line(&stdout))
                .unwrap_or_else(|| code.map_or_else(|| "no output".to_string(), |c| format!("exit {c}")));
            failed(format!(
                "netcoredbg --version failed at {} ({detail}). Re-run ./scripts/provision-netcoredbg.sh to restore the bundled debugger.",
                program.display()
            ))
        }
    }
}

fn parse_version_token(line: &str) -> Option<&str> {
    let rest = line.trim().strip_prefix("NET Core debugger")?;
    let token = rest.trim().split_whitespace().next()?;
    if token.is_empty() {
        None
    } else {
        Some(token)
    }
}

fn parse_major(version: &str) -> Option<u32> {
    version
        .split(['.', '-', '+'])
        .next()
        .and_then(|major| major.parse::<u32>().ok())
}

fn first_line(text: &str) -> Option<String> {
    let line = text.lines().map(str::trim).find(|line| !line.is_empty())?;
    let mut cleaned: String = line
        .chars()
        .map(|c| if c.is_control() { ' ' } else { c })
        .collect();
    if cleaned.len() > 200 {
        let mut end = 200;
        while !cleaned.is_char_boundary(end) {
            end -= 1;
        }
        cleaned.truncate(end);
        cleaned.push_str("...");
    }
    Some(cleaned)
}
