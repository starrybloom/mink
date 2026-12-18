//! Capability checks for external developer tools used by workspace actions.
//!
//! Probing is read-only and side-effect free: it never installs tools,
//! toolchains, or targets, and it never touches project files. Every call
//! re-probes the tool so retrying after an installation or configuration change
//! refreshes the status without relaunching Mink.
//!
//! These functions are intentionally not exported directly through UniFFI;
//! callers reach them through the trust-guarded workspace tool entry points.

use std::fs::{File, OpenOptions};
use std::io::Read;
use std::path::{Path, PathBuf};
use std::process::{Child, Command, Stdio};
use std::sync::Mutex;
use std::sync::atomic::{AtomicU64, Ordering};
use std::thread;
use std::time::{Duration, Instant};

/// Cargo version required for Cargo build/check of edition 2024 projects.
const MIN_CARGO_VERSION: Version = Version {
    major: 1,
    minor: 85,
    patch: 0,
};

/// Upper bound on how long a single capability probe may take.
const PROBE_TIMEOUT: Duration = Duration::from_secs(5);

/// Poll interval while waiting for the probed process to exit.
const POLL_INTERVAL: Duration = Duration::from_millis(10);

/// Result of probing an external tool.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct ToolStatus {
    /// One of `available`, `missing`, `incompatible`, or `failed`.
    pub state: String,
    /// Human-readable explanation with an actionable recovery step.
    pub message: String,
}

pub const STATE_AVAILABLE: &str = "available";
pub const STATE_MISSING: &str = "missing";
pub const STATE_INCOMPATIBLE: &str = "incompatible";
pub const STATE_FAILED: &str = "failed";

/// Checks whether Cargo is installed and compatible for build/check actions.
///
/// Runs `cargo --version` outside any project directory with rustup
/// auto-install and update checks disabled, bounded by [`PROBE_TIMEOUT`].
/// Calling this again always performs a fresh probe.
pub(crate) fn probe_cargo(slot: &Mutex<Option<Child>>, started: impl FnOnce()) -> ToolStatus {
    classify_probe(run_registered_probe(
        Path::new("cargo"),
        PROBE_TIMEOUT,
        slot,
        started,
    ))
}

#[cfg(test)]
fn probe_cargo_program(program: &Path, timeout: Duration) -> ToolStatus {
    classify_probe(run_probe(program, timeout))
}

fn classify_probe(outcome: Outcome) -> ToolStatus {
    match outcome {
        Outcome::NotFound => ToolStatus {
            state: STATE_MISSING.into(),
            message: "Cargo was not found on PATH. Install Rust from https://rustup.rs or your system package manager, then retry.".into(),
        },
        Outcome::TimedOut => ToolStatus {
            state: STATE_FAILED.into(),
            message: "Cargo timed out while checking its version. Verify your Rust installation is not blocked or waiting for input, then retry.".into(),
        },
        Outcome::IoError(detail) => ToolStatus {
            state: STATE_FAILED.into(),
            message: format!(
                "Cargo could not be started ({detail}). Verify your Rust installation and PATH, then retry."
            ),
        },
        Outcome::Exited {
            success,
            stdout,
            stderr,
        } => classify_output(success, &stdout, &stderr),
    }
}

fn classify_output(success: bool, stdout: &str, stderr: &str) -> ToolStatus {
    if !success {
        let detail = first_line(stderr)
            .or_else(|| first_line(stdout))
            .unwrap_or_else(|| "no error output".to_string());
        return ToolStatus {
            state: STATE_FAILED.into(),
            message: format!(
                "Cargo failed to report its version ({detail}). Verify your Rust installation, then retry."
            ),
        };
    }

    let Some(version) = parse_cargo_version(stdout) else {
        let detail = first_line(stdout).unwrap_or_else(|| "empty output".to_string());
        return ToolStatus {
            state: STATE_FAILED.into(),
            message: format!(
                "Cargo reported an unrecognized version ({detail}). Reinstall or update Rust, then retry."
            ),
        };
    };

    if version < MIN_CARGO_VERSION {
        return ToolStatus {
            state: STATE_INCOMPATIBLE.into(),
            message: format!(
                "Cargo {version} is installed, but Cargo {} or newer is required. Update Rust with `rustup update stable` or your system package manager, then retry.",
                MIN_CARGO_VERSION
            ),
        };
    }

    ToolStatus {
        state: STATE_AVAILABLE.into(),
        message: format!("Cargo {version} is available."),
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord)]
struct Version {
    major: u64,
    minor: u64,
    patch: u64,
}

impl std::fmt::Display for Version {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        write!(f, "{}.{}.{}", self.major, self.minor, self.patch)
    }
}

/// Extracts the version from a `cargo --version` line such as
/// `cargo 1.90.0 (1159e78c4 2025-09-14)` or `cargo 1.91.0-nightly (...)`.
fn parse_cargo_version(output: &str) -> Option<Version> {
    let line = output
        .lines()
        .map(str::trim)
        .find(|line| line.starts_with("cargo "))?;
    let token = line.split_whitespace().nth(1)?;
    parse_version_token(token)
}

fn parse_version_token(token: &str) -> Option<Version> {
    // Ignore pre-release/build suffixes; the edition 2024 cutoff is decided by
    // the numeric release, which also lets nightly builds of a new release pass.
    let core = token.split(['-', '+']).next()?;
    let mut parts = core.split('.');
    let major = parts.next()?.parse().ok()?;
    let minor = parts.next()?.parse().ok()?;
    let patch = parts.next()?.parse().ok()?;
    if parts.next().is_some() {
        return None;
    }
    Some(Version {
        major,
        minor,
        patch,
    })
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

enum Outcome {
    Exited {
        success: bool,
        stdout: String,
        stderr: String,
    },
    TimedOut,
    NotFound,
    IoError(String),
}

/// Captured stdout/stderr go to temporary files rather than pipes so a timed
/// out child (or a grandchild that inherits its descriptors) can never block
/// the probe on a full pipe or an unread reader.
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
        let base = format!("mink-capability-{}-{nanos}-{id}", std::process::id());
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

#[cfg(test)]
fn run_probe(program: &Path, timeout: Duration) -> Outcome {
    run_registered_probe(program, timeout, &Mutex::new(None), || {})
}

fn run_registered_probe(
    program: &Path,
    timeout: Duration,
    slot: &Mutex<Option<Child>>,
    started: impl FnOnce(),
) -> Outcome {
    let (files, stdout, stderr) = match OutputFiles::create() {
        Ok(parts) => parts,
        Err(detail) => return Outcome::IoError(detail),
    };

    let mut command = Command::new(program);
    command
        .arg("--version")
        .stdin(Stdio::null())
        .stdout(Stdio::from(stdout))
        .stderr(Stdio::from(stderr))
        // Run outside any project so no rust-toolchain.toml or manifest override
        // can redirect the probe or trigger a toolchain fetch.
        .current_dir(std::env::temp_dir())
        // Environment-only cargo/rustup probes: never install toolchains or
        // touch the network. This module performs no installs.
        .env("RUSTUP_AUTO_INSTALL", "0")
        .env("RUSTUP_NO_UPDATE_CHECK", "1");

    #[cfg(unix)]
    std::os::unix::process::CommandExt::process_group(&mut command, 0);
    *slot.lock().unwrap() = Some(match command.spawn() {
        Ok(child) => child,
        Err(error) if error.kind() == std::io::ErrorKind::NotFound => return Outcome::NotFound,
        Err(error) => return Outcome::IoError(error.to_string()),
    });
    started();
    let deadline = Instant::now() + timeout;
    let status = loop {
        let mut guard = slot.lock().unwrap();
        let Some(child) = guard.as_mut() else {
            return Outcome::IoError("probe cancelled".into());
        };
        match child.try_wait() {
            Ok(Some(status)) => {
                guard.take();
                break Some(status);
            }
            Ok(None) if Instant::now() < deadline => {
                drop(guard);
                thread::sleep(POLL_INTERVAL);
            }
            _ => {
                #[cfg(unix)]
                unsafe {
                    libc::kill(-(child.id() as i32), libc::SIGKILL);
                }
                let _ = child.kill();
                let _ = child.wait();
                guard.take();
                break None;
            }
        }
    };

    let (stdout, stderr) = files.read_and_cleanup();

    match status {
        Some(status) => Outcome::Exited {
            success: status.success(),
            stdout,
            stderr,
        },
        None => Outcome::TimedOut,
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::fs;
    use std::path::PathBuf;
    use std::sync::atomic::{AtomicU64, Ordering};

    static NEXT_ID: AtomicU64 = AtomicU64::new(0);

    struct TempDir {
        path: PathBuf,
    }

    impl TempDir {
        fn new() -> Self {
            let id = NEXT_ID.fetch_add(1, Ordering::Relaxed);
            let path = std::env::temp_dir()
                .join(format!("mink-capability-test-{}-{id}", std::process::id()));
            fs::create_dir_all(&path).expect("create temp dir");
            Self { path }
        }

        fn script(&self, name: &str, body: &str) -> PathBuf {
            let path = self.path.join(name);
            fs::write(&path, format!("#!/bin/sh\n{body}\n")).expect("write script");
            #[cfg(unix)]
            {
                use std::os::unix::fs::PermissionsExt;
                fs::set_permissions(&path, fs::Permissions::from_mode(0o755))
                    .expect("make script executable");
            }
            path
        }
    }

    impl Drop for TempDir {
        fn drop(&mut self) {
            let _ = fs::remove_dir_all(&self.path);
        }
    }

    const SHORT_TIMEOUT: Duration = Duration::from_secs(3);

    #[test]
    fn parse_version_handles_release_and_nightly() {
        assert_eq!(
            parse_cargo_version("cargo 1.90.0 (1159e78c4 2025-09-14)"),
            Some(Version {
                major: 1,
                minor: 90,
                patch: 0
            })
        );
        assert_eq!(
            parse_cargo_version("cargo 1.91.0-nightly (abc 2025-10-01)"),
            Some(Version {
                major: 1,
                minor: 91,
                patch: 0
            })
        );
        assert_eq!(
            parse_cargo_version("cargo 1.85.0"),
            Some(Version {
                major: 1,
                minor: 85,
                patch: 0
            })
        );
        assert_eq!(
            parse_cargo_version("cargo 1.85.0+meta"),
            Some(Version {
                major: 1,
                minor: 85,
                patch: 0
            })
        );
    }

    #[test]
    fn parse_version_rejects_invalid_output() {
        assert_eq!(parse_cargo_version(""), None);
        assert_eq!(parse_cargo_version("rustc 1.85.0"), None);
        assert_eq!(parse_cargo_version("cargo 1.85"), None);
        assert_eq!(parse_cargo_version("cargo 1.85.0.1"), None);
        assert_eq!(parse_cargo_version("cargo abc.def.ghi"), None);
    }

    #[test]
    fn available_cargo_reports_available() {
        let dir = TempDir::new();
        let script = dir.script("cargo", "echo 'cargo 1.90.0 (1159e78c4 2025-09-14)'");
        let status = probe_cargo_program(&script, SHORT_TIMEOUT);
        assert_eq!(status.state, STATE_AVAILABLE);
        assert!(status.message.contains("1.90.0"));
    }

    #[test]
    fn minimum_supported_cargo_is_available() {
        let dir = TempDir::new();
        let script = dir.script("cargo", "echo 'cargo 1.85.0 (abc 2025-02-20)'");
        let status = probe_cargo_program(&script, SHORT_TIMEOUT);
        assert_eq!(status.state, STATE_AVAILABLE);
    }

    #[test]
    fn missing_cargo_reports_missing_with_recovery() {
        let dir = TempDir::new();
        let missing = dir.path.join("does-not-exist");
        let status = probe_cargo_program(&missing, SHORT_TIMEOUT);
        assert_eq!(status.state, STATE_MISSING);
        assert!(status.message.contains("rustup.rs"));
        assert!(status.message.contains("retry"));
    }

    #[test]
    fn old_cargo_reports_incompatible_with_recovery() {
        let dir = TempDir::new();
        let script = dir.script("cargo", "echo 'cargo 1.80.0 (abc 2024-01-01)'");
        let status = probe_cargo_program(&script, SHORT_TIMEOUT);
        assert_eq!(status.state, STATE_INCOMPATIBLE);
        assert!(status.message.contains("1.80.0"));
        assert!(status.message.contains("1.85.0"));
        assert!(status.message.contains("rustup update"));
        assert!(status.message.contains("retry"));
    }

    #[test]
    fn failing_cargo_reports_failed_with_recovery() {
        let dir = TempDir::new();
        let script = dir.script(
            "cargo",
            "echo 'error: no default toolchain configured' >&2\nexit 101",
        );
        let status = probe_cargo_program(&script, SHORT_TIMEOUT);
        assert_eq!(status.state, STATE_FAILED);
        assert!(status.message.contains("no default toolchain configured"));
        assert!(status.message.contains("retry"));
    }

    #[test]
    fn hanging_cargo_times_out_and_is_killed() {
        let dir = TempDir::new();
        let script = dir.script("cargo", "sleep 5\necho 'cargo 1.90.0'");
        let started = Instant::now();
        let status = probe_cargo_program(&script, Duration::from_millis(300));
        assert_eq!(status.state, STATE_FAILED);
        assert!(status.message.contains("timed out"));
        assert!(status.message.contains("retry"));
        assert!(
            started.elapsed() < Duration::from_secs(2),
            "probe should return promptly after timeout"
        );
    }

    #[test]
    fn unrecognized_version_output_reports_failed() {
        let dir = TempDir::new();
        let script = dir.script("cargo", "echo 'something unexpected'");
        let status = probe_cargo_program(&script, SHORT_TIMEOUT);
        assert_eq!(status.state, STATE_FAILED);
        assert!(status.message.contains("retry"));
    }

    #[test]
    fn retry_reflects_newly_installed_cargo() {
        let dir = TempDir::new();
        let cargo = dir.path.join("cargo");

        let before = probe_cargo_program(&cargo, SHORT_TIMEOUT);
        assert_eq!(before.state, STATE_MISSING);

        fs::write(&cargo, "#!/bin/sh\necho 'cargo 1.90.0 (abc 2025-09-14)'\n").unwrap();
        #[cfg(unix)]
        {
            use std::os::unix::fs::PermissionsExt;
            fs::set_permissions(&cargo, fs::Permissions::from_mode(0o755)).unwrap();
        }

        let after = probe_cargo_program(&cargo, SHORT_TIMEOUT);
        assert_eq!(after.state, STATE_AVAILABLE);
    }

    #[test]
    fn probe_disables_rustup_auto_install_and_update_checks() {
        let dir = TempDir::new();
        let script = dir.script(
            "cargo",
            "echo \"cargo 1.90.0 $RUSTUP_AUTO_INSTALL $RUSTUP_NO_UPDATE_CHECK\"",
        );
        let outcome = run_probe(&script, SHORT_TIMEOUT);
        let Outcome::Exited { stdout, .. } = outcome else {
            panic!("expected exited outcome");
        };
        assert!(stdout.contains("1.90.0 0 1"), "unexpected output: {stdout}");
    }

    #[test]
    fn probe_runs_outside_project_context() {
        let dir = TempDir::new();
        let script = dir.script("cargo", "pwd -P");
        let outcome = run_probe(&script, SHORT_TIMEOUT);
        let Outcome::Exited {
            success, stdout, ..
        } = outcome
        else {
            panic!("expected exited outcome");
        };
        assert!(success);
        let probed_dir = PathBuf::from(stdout.trim());
        let expected = fs::canonicalize(std::env::temp_dir()).unwrap();
        assert_eq!(probed_dir, expected);
        let repo = fs::canonicalize(env!("CARGO_MANIFEST_DIR")).unwrap();
        assert_ne!(probed_dir, repo);
    }
}
