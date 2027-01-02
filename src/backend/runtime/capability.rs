//! Resolve the .NET SDK using the same host and working directory as Build and Check.

use std::fs::{File, OpenOptions};
use std::io::Read;
use std::path::{Path, PathBuf};
use std::process::{Child, Command, Stdio};
use std::sync::Mutex;
use std::sync::atomic::{AtomicU64, Ordering};
use std::thread;
use std::time::{Duration, Instant};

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

pub(crate) const INSTALL: &str =
    "Install the .NET SDK from https://dotnet.microsoft.com/download, then retry.";

pub(crate) fn dotnet(workspace: &Path) -> Command {
    let mut command = Command::new("dotnet");
    // Finder launches do not inherit shell profiles or /etc/paths.d/dotnet.
    #[cfg(target_os = "macos")]
    if let Some(mut path) = std::env::var_os("PATH")
        && std::env::split_paths(&path).any(|dir| dir == Path::new("/usr/bin"))
    {
        path.push(":/usr/local/share/dotnet:/opt/homebrew/bin:/usr/local/bin");
        command.env("PATH", path);
    }
    command
        .current_dir(workspace)
        .env("DOTNET_CLI_TELEMETRY_OPTOUT", "1")
        .env("DOTNET_NOLOGO", "1")
        .env("DOTNET_CLI_WORKLOAD_UPDATE_NOTIFY_DISABLE", "true")
        .env("DOTNET_CLI_UI_LANGUAGE", "en-US");
    command
}

// Let the host resolve global.json, including parent directories and rollForward.
pub(crate) fn probe_sdk(
    workspace: &Path,
    slot: &Mutex<Option<Child>>,
    started: impl FnOnce(),
) -> ToolStatus {
    classify_probe(run_registered_probe(
        dotnet(workspace),
        PROBE_TIMEOUT,
        slot,
        started,
    ))
}

fn classify_probe(outcome: Outcome) -> ToolStatus {
    let (state, message) = match outcome {
        Outcome::NotFound => (
            STATE_MISSING,
            format!("dotnet was not found on PATH. {INSTALL}"),
        ),
        Outcome::TimedOut => (
            STATE_FAILED,
            "The .NET SDK check timed out. Verify your installation and retry.".into(),
        ),
        Outcome::IoError(detail) => (
            STATE_FAILED,
            format!("Could not check the .NET SDK ({detail}). Verify your installation and retry."),
        ),
        Outcome::Exited {
            code: Some(0),
            stdout,
            ..
        } => {
            let version = stdout.trim();
            let mut parts = version
                .split(['-', '+'])
                .next()
                .unwrap_or_default()
                .split('.');
            if (0..3).all(|_| parts.next().is_some_and(|part| part.parse::<u32>().is_ok()))
                && parts.next().is_none()
            {
                (STATE_AVAILABLE, format!(".NET SDK {version} is available."))
            } else {
                (
                    STATE_FAILED,
                    "Unrecognized dotnet version. Check your .NET installation and retry.".into(),
                )
            }
        }
        Outcome::Exited {
            code,
            stderr,
            stdout,
        } => {
            let requested = stderr
                .lines()
                .find_map(|line| line.trim().strip_prefix("Requested SDK version:"));
            if let Some(version) = requested {
                (
                    STATE_INCOMPATIBLE,
                    format!(
                        "Install .NET SDK {} or update global.json, then retry.",
                        version.trim()
                    ),
                )
            } else if stderr.contains("No .NET SDKs were found") || code == Some(145) {
                (STATE_MISSING, INSTALL.into())
            } else if code == Some(155) || stderr.contains("compatible .NET SDK was not found") {
                (STATE_INCOMPATIBLE, "No compatible .NET SDK. Check global.json and installed SDKs with dotnet --list-sdks, then retry.".into())
            } else {
                let detail = first_line(&stderr)
                    .or_else(|| first_line(&stdout))
                    .unwrap_or_else(|| "no output".into());
                (
                    STATE_FAILED,
                    format!(
                        "dotnet --version failed ({detail}). Check your .NET installation and retry."
                    ),
                )
            }
        }
    };
    ToolStatus {
        state: state.into(),
        message,
    }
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
        code: Option<i32>,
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

fn run_registered_probe(
    mut command: Command,
    timeout: Duration,
    slot: &Mutex<Option<Child>>,
    started: impl FnOnce(),
) -> Outcome {
    let (files, stdout, stderr) = match OutputFiles::create() {
        Ok(parts) => parts,
        Err(detail) => return Outcome::IoError(detail),
    };

    command
        .arg("--version")
        .stdin(Stdio::null())
        .stdout(Stdio::from(stdout))
        .stderr(Stdio::from(stderr));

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
            code: status.code(),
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

    fn probe_with_timeout(path: &Path, timeout: Duration) -> ToolStatus {
        classify_probe(run_registered_probe(
            Command::new(path),
            timeout,
            &Mutex::new(None),
            || {},
        ))
    }

    fn probe(path: &Path) -> ToolStatus {
        // These scripts finish in milliseconds; allow a wide margin so a
        // loaded host cannot turn normal completion into a probe timeout.
        probe_with_timeout(path, Duration::from_secs(30))
    }

    #[test]
    fn retry_after_install_and_preview_sdk() {
        let dir = TempDir::new();
        let path = dir.path.join("dotnet");
        assert_eq!(probe(&path).state, STATE_MISSING);
        dir.script(
            "dotnet",
            r#"[ "$1" = --version ] && echo 10.0.100-preview.3"#,
        );
        let status = probe(&path);
        assert_eq!(status.state, STATE_AVAILABLE);
        assert!(status.message.contains("10.0.100-preview.3"));
    }

    #[test]
    fn distinguishes_runtime_only_incompatible_and_failed_hosts() {
        let dir = TempDir::new();
        for (body, expected) in [
            (
                "echo 'No .NET SDKs were found.' >&2; exit 145",
                STATE_MISSING,
            ),
            ("exit 155", STATE_INCOMPATIBLE),
            ("echo broken >&2; exit 1", STATE_FAILED),
            ("echo invalid", STATE_FAILED),
        ] {
            assert_eq!(probe(&dir.script("dotnet", body)).state, expected);
        }
    }

    #[test]
    fn hanging_host_is_stopped() {
        let dir = TempDir::new();
        let status = probe_with_timeout(
            &dir.script("dotnet", "exec sleep 30"),
            Duration::from_millis(300),
        );
        assert_eq!(status.state, STATE_FAILED);
        assert!(status.message.contains("timed out"));
    }
}
