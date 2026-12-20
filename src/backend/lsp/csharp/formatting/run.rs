//! One-shot CSharpier process execution with bounded input/output and timeout.

use std::io::{self, Read, Write};
use std::path::Path;
use std::process::{Command, Stdio};
use std::sync::Arc;
use std::sync::mpsc::{self, RecvTimeoutError};
use std::thread;
use std::time::{Duration, Instant};

use super::resolve::FormatCommand;
use super::types::FormatError;

/// Default deadline for one explicit formatting request.
pub const DEFAULT_FORMAT_TIMEOUT: Duration = Duration::from_secs(15);

/// Upper bound on formatter output: a broken or hostile formatter must not
/// balloon memory. Anything larger is reported instead of buffered.
pub const MAX_FORMAT_OUTPUT: usize = 64 * 1024 * 1024;

/// Cap on captured stderr: enough for any real diagnostic, bounded so a
/// runaway formatter cannot flood memory with error text.
const STDERR_CAP: usize = 64 * 1024;

/// After the child exits, its pipes should close immediately; bound the wait
/// so an inherited descriptor can never hang the caller.
const OUTPUT_GRACE: Duration = Duration::from_secs(2);

/// Spawn `command` once in `cwd`, pipe `input` to stdin, and return stdout.
///
/// Stdin is written on a helper thread and stdout/stderr are drained on
/// helper threads so large buffers cannot deadlock on pipe capacity. On
/// timeout the child is killed and reaped; stderr is captured for failures.
pub fn run_formatter(
    command: &FormatCommand,
    cwd: &Path,
    input: &str,
    timeout: Duration,
) -> Result<String, FormatError> {
    run_formatter_bounded(command, cwd, input, timeout, MAX_FORMAT_OUTPUT)
}

/// [`run_formatter`] with an explicit output cap (testable without generating
/// 64 MB of output).
pub fn run_formatter_bounded(
    command: &FormatCommand,
    cwd: &Path,
    input: &str,
    timeout: Duration,
    max_output: usize,
) -> Result<String, FormatError> {
    with_sigpipe_ignored(|| run_formatter_inner(command, cwd, input, timeout, max_output))
}

/// SIGPIPE-aware entry point. When mink runs as a `staticlib` inside the
/// Swift app there is no Rust runtime `main` to set SIGPIPE to ignore, so a
/// CSharpier that exits without draining stdin would otherwise terminate the
/// whole application. The disposition is ignored for the duration of the
/// request and restored afterwards; writes that hit a closed pipe then fail
/// with `EPIPE` and are reported like any other formatter failure.
#[cfg(unix)]
fn with_sigpipe_ignored<T>(run: impl FnOnce() -> T) -> T {
    unsafe extern "C" {
        fn signal(signal: i32, handler: usize) -> usize;
    }
    // SIGPIPE = 13 and SIG_IGN = 1 on macOS and Linux.
    const SIGPIPE: i32 = 13;
    const SIG_IGN: usize = 1;
    let previous = unsafe { signal(SIGPIPE, SIG_IGN) };
    let result = run();
    unsafe {
        signal(SIGPIPE, previous);
    }
    result
}

#[cfg(not(unix))]
fn with_sigpipe_ignored<T>(run: impl FnOnce() -> T) -> T {
    run()
}

fn run_formatter_inner(
    command: &FormatCommand,
    cwd: &Path,
    input: &str,
    timeout: Duration,
    max_output: usize,
) -> Result<String, FormatError> {
    let started = Instant::now();
    let mut child_command = Command::new(&command.program);
    child_command
        .args(&command.args)
        .current_dir(cwd)
        .stdin(Stdio::piped())
        .stdout(Stdio::piped())
        .stderr(Stdio::piped());
    for (name, value) in runtime_env(&command.program) {
        child_command.env(name, value);
    }
    let mut child = child_command
        .spawn()
        .map_err(|error| FormatError::SpawnFailed {
            message: format!(
                "Could not start CSharpier ({}): {error}",
                command.program.display()
            ),
        })?;
    let pid = child.id();
    let stdin = child.stdin.take();
    let stdout = child.stdout.take();
    let stderr = child.stderr.take();

    // The buffer is shared with the writer thread without copying its bytes.
    let input: Arc<str> = Arc::from(input);
    thread::spawn(move || {
        if let Some(mut pipe) = stdin {
            // A child may exit without reading stdin; its exit status and
            // stderr explain the outcome, so a broken pipe is not fatal here.
            let _ = pipe.write_all(input.as_bytes());
        }
    });

    let (stdout_tx, stdout_rx) = mpsc::channel();
    thread::spawn(move || {
        let _ = stdout_tx.send(read_all_bounded(stdout, max_output));
    });
    let (stderr_tx, stderr_rx) = mpsc::channel();
    thread::spawn(move || {
        let _ = stderr_tx.send(read_capped(stderr, STDERR_CAP));
    });

    let (exit_tx, exit_rx) = mpsc::channel();
    thread::spawn(move || {
        let _ = exit_tx.send(child.wait());
    });

    let timeout_ms = u64::try_from(timeout.as_millis()).unwrap_or(u64::MAX);
    let remaining = timeout.saturating_sub(started.elapsed());
    let status = match exit_rx.recv_timeout(remaining) {
        Ok(Ok(status)) => status,
        Ok(Err(error)) => {
            return Err(FormatError::FormatterFailed {
                message: format!("Could not wait for CSharpier: {error}"),
                exit_code: None,
                stderr: String::new(),
            });
        }
        Err(RecvTimeoutError::Timeout) => {
            if let Ok(Ok(status)) = exit_rx.try_recv() {
                status
            } else {
                kill_pid(pid);
                // Reap the killed child so no zombie survives the timeout.
                let _ = exit_rx.recv_timeout(OUTPUT_GRACE);
                return Err(timeout_error(timeout_ms));
            }
        }
        Err(RecvTimeoutError::Disconnected) => {
            return Err(FormatError::FormatterFailed {
                message: "CSharpier exited before reporting a status".to_string(),
                exit_code: None,
                stderr: String::new(),
            });
        }
    };

    let stdout = recv_output(&stdout_rx, "CSharpier output", status.code(), timeout_ms)?;
    let stdout = stdout.map_err(|limit| FormatError::OutputTooLarge {
        message: format!(
            "CSharpier produced more than {limit} bytes of output; the buffer was kept"
        ),
        limit,
    })?;
    let stderr = match stderr_rx.recv_timeout(OUTPUT_GRACE) {
        Ok(Ok(bytes)) => bytes,
        Ok(Err(error)) => {
            return Err(FormatError::FormatterFailed {
                message: format!("Could not read CSharpier error output: {error}"),
                exit_code: status.code(),
                stderr: String::new(),
            });
        }
        Err(_) => {
            return Err(FormatError::FormatterFailed {
                message: "Timed out reading CSharpier error output".to_string(),
                exit_code: status.code(),
                stderr: String::new(),
            });
        }
    };
    let stderr = String::from_utf8_lossy(&stderr).trim().to_string();

    if !status.success() {
        let exit_code = status.code();
        let outcome = match exit_code {
            Some(code) => format!("exit code {code}"),
            None => status.to_string(),
        };
        let message = if stderr.is_empty() {
            format!("CSharpier failed with {outcome}")
        } else {
            format!("CSharpier failed with {outcome}: {stderr}")
        };
        return Err(FormatError::FormatterFailed {
            message,
            exit_code,
            stderr,
        });
    }

    String::from_utf8(stdout).map_err(|_| FormatError::InvalidOutput {
        message: "CSharpier produced output that is not valid UTF-8".to_string(),
    })
}

fn recv_output(
    receiver: &mpsc::Receiver<io::Result<Result<Vec<u8>, usize>>>,
    label: &str,
    exit_code: Option<i32>,
    timeout_ms: u64,
) -> Result<Result<Vec<u8>, usize>, FormatError> {
    match receiver.recv_timeout(OUTPUT_GRACE) {
        Ok(Ok(bytes)) => Ok(bytes),
        Ok(Err(error)) => Err(FormatError::FormatterFailed {
            message: format!("Could not read {label}: {error}"),
            exit_code,
            stderr: String::new(),
        }),
        Err(_) => Err(timeout_error(timeout_ms)),
    }
}

fn timeout_error(timeout_ms: u64) -> FormatError {
    FormatError::Timeout {
        message: format!("CSharpier did not finish within {timeout_ms} ms and was stopped"),
        timeout_ms,
    }
}

/// Read at most `limit + 1` bytes so an oversized output is detectable while
/// still bounded; the extra byte distinguishes "exactly the limit" from
/// "over the limit".
fn read_all_bounded(pipe: Option<impl Read>, limit: usize) -> io::Result<Result<Vec<u8>, usize>> {
    let Some(pipe) = pipe else {
        return Ok(Ok(Vec::new()));
    };
    let mut bytes = Vec::new();
    let mut limited = pipe.take(limit as u64 + 1);
    limited.read_to_end(&mut bytes)?;
    if bytes.len() > limit {
        Ok(Err(limit))
    } else {
        Ok(Ok(bytes))
    }
}

/// Read at most `limit` bytes and truncate the tail: stderr only explains a
/// failure, and a flood must not grow memory. The caller already reports the
/// exit code, so losing the tail is acceptable.
fn read_capped(pipe: Option<impl Read>, limit: usize) -> io::Result<Vec<u8>> {
    let Some(pipe) = pipe else {
        return Ok(Vec::new());
    };
    let mut bytes = Vec::new();
    let mut limited = pipe.take(limit as u64 + 1);
    limited.read_to_end(&mut bytes)?;
    bytes.truncate(limit);
    Ok(bytes)
}

/// If the resolved CSharpier host sits next to a private `.NET` runtime
/// directory, point the child at it (matching the Roslyn worker layout).
fn runtime_env(program: &Path) -> Vec<(String, String)> {
    let Some(parent) = program.parent() else {
        return Vec::new();
    };
    let runtime = parent.join("dotnet");
    let dotnet = runtime.join(format!("dotnet{}", std::env::consts::EXE_SUFFIX));
    if !dotnet.is_file() {
        return Vec::new();
    }
    let root = runtime.to_string_lossy().into_owned();
    let arch = if cfg!(target_arch = "aarch64") {
        "ARM64"
    } else {
        "X64"
    };
    vec![
        ("DOTNET_ROOT".to_string(), root.clone()),
        (format!("DOTNET_ROOT_{arch}"), root),
    ]
}

#[cfg(unix)]
fn kill_pid(pid: u32) {
    unsafe extern "C" {
        fn kill(pid: i32, sig: i32) -> i32;
    }
    const SIGKILL: i32 = 9;
    if let Ok(pid) = i32::try_from(pid) {
        unsafe {
            kill(pid, SIGKILL);
        }
    }
}

#[cfg(windows)]
fn kill_pid(pid: u32) {
    let _ = Command::new("taskkill")
        .args(["/F", "/PID", &pid.to_string()])
        .stdin(Stdio::null())
        .stdout(Stdio::null())
        .stderr(Stdio::null())
        .status();
}

#[cfg(not(any(unix, windows)))]
fn kill_pid(_pid: u32) {}
