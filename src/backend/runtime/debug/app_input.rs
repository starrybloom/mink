//! Standard input for a launched debuggee (#542).
//!
//! The adapter's own stdin carries DAP frames, so each launch that wants input
//! gets a private terminal: `/bin/sh` points the target's stdin at it and then
//! `exec`s the target, which keeps the process ID the debugger attached to.
//! Output still flows through the adapter.

use std::ffi::CStr;
use std::io;
use std::os::fd::{AsRawFd, FromRawFd, OwnedFd, RawFd};
use std::sync::atomic::{AtomicU64, Ordering};
use std::time::{Duration, Instant};

/// macOS drops what exceeds `MAX_CANON` (1024) on a line, so refuse it instead.
pub const MAX_INPUT_LINE_BYTES: usize = 1000;
const WRITE_TIMEOUT: Duration = Duration::from_millis(500);
const WRAPPER: &str = "/bin/sh";
/// Holds no double quote: netcoredbg wraps each argument in them without
/// escaping. Splitting and globbing are off instead, so `$@` arrives intact.
const SCRIPT: &str = "set -f; IFS=; exec $@ <> $0";

static NEXT_GENERATION: AtomicU64 = AtomicU64::new(1);

#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum ApplicationInputState {
    Available,
    Unsupported,
    Attached,
    Closed,
    Exited,
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct ApplicationInputStatus {
    pub session_id: u64,
    pub state: ApplicationInputState,
    /// Identifies this launch's input; 0 when there is none.
    pub process_generation: u64,
    pub process_id: Option<u32>,
    pub message: String,
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct ApplicationInputResult {
    pub accepted: bool,
    pub state: ApplicationInputState,
    pub message: String,
}

/// The launch-owned terminal. Dropping it gives the target end of file.
pub(crate) struct AppInput {
    master: OwnedFd,
    /// Held open so a line sent before the target opens the terminal is kept.
    _slave: OwnedFd,
    tty: String,
    generation: u64,
    broken: bool,
}

impl AppInput {
    pub(crate) fn open() -> io::Result<Self> {
        let (mut master, mut slave) = (-1, -1);
        // SAFETY: both out-pointers are valid; the optional arguments are null.
        let opened = unsafe {
            libc::openpty(
                &mut master,
                &mut slave,
                std::ptr::null_mut(),
                std::ptr::null_mut(),
                std::ptr::null_mut(),
            )
        };
        check(opened)?;
        // SAFETY: openpty succeeded, so both descriptors are open and unowned.
        let (master, slave) =
            unsafe { (OwnedFd::from_raw_fd(master), OwnedFd::from_raw_fd(slave)) };
        // The adapter must not inherit either end, or end of file never arrives.
        for fd in [master.as_raw_fd(), slave.as_raw_fd()] {
            // SAFETY: fd is open.
            check(unsafe { libc::fcntl(fd, libc::F_SETFD, libc::FD_CLOEXEC) })?;
        }
        // SAFETY: master is open.
        check(unsafe { libc::fcntl(master.as_raw_fd(), libc::F_SETFL, libc::O_NONBLOCK) })?;
        configure(slave.as_raw_fd())?;

        let mut name = [0; 128];
        // SAFETY: the buffer is writable for the length passed.
        let failed = unsafe { libc::ttyname_r(slave.as_raw_fd(), name.as_mut_ptr(), name.len()) };
        if failed != 0 {
            return Err(io::Error::from_raw_os_error(failed));
        }
        // SAFETY: ttyname_r succeeded, so the buffer is NUL terminated.
        let tty = unsafe { CStr::from_ptr(name.as_ptr()) }
            .to_string_lossy()
            .into_owned();
        Ok(Self {
            master,
            _slave: slave,
            tty,
            generation: NEXT_GENERATION.fetch_add(1, Ordering::Relaxed),
            broken: false,
        })
    }

    pub(crate) fn generation(&self) -> u64 {
        self.generation
    }

    pub(crate) fn is_broken(&self) -> bool {
        self.broken
    }

    /// Adapter `program` and `args` that run the target with this terminal as stdin.
    pub(crate) fn wrap(&self, program: &str, args: &[String]) -> (&'static str, Vec<String>) {
        let mut wrapped = vec![
            "-c".to_string(),
            SCRIPT.to_string(),
            self.tty.clone(),
        ];
        // The adapter adds the host itself for a DLL; behind a shell we must.
        if program.to_ascii_lowercase().ends_with(".dll") {
            wrapped.push("dotnet".to_string());
        }
        wrapped.push(program.to_string());
        wrapped.extend_from_slice(args);
        (WRAPPER, wrapped)
    }

    /// Writes one line, waiting a bounded time for the target to make room.
    pub(crate) fn send_line(&mut self, line: &str) -> Result<(), String> {
        if line.len() > MAX_INPUT_LINE_BYTES {
            return Err(format!(
                "A line can be at most {MAX_INPUT_LINE_BYTES} bytes."
            ));
        }
        if line.chars().any(|c| c.is_control() && c != '\t') {
            return Err("Send one line at a time, without control characters.".to_string());
        }
        let mut bytes = Vec::with_capacity(line.len() + 1);
        bytes.extend_from_slice(line.as_bytes());
        bytes.push(b'\n');

        let deadline = Instant::now() + WRITE_TIMEOUT;
        let mut written = 0;
        while written < bytes.len() {
            let rest = &bytes[written..];
            // SAFETY: rest is valid for its length and master is open.
            let count =
                unsafe { libc::write(self.master.as_raw_fd(), rest.as_ptr().cast(), rest.len()) };
            if count > 0 {
                written += count as usize;
                continue;
            }
            let error = io::Error::last_os_error();
            let full = count == 0 || error.kind() == io::ErrorKind::WouldBlock;
            if error.kind() == io::ErrorKind::Interrupted {
                continue;
            }
            if full && Instant::now() < deadline {
                std::thread::sleep(Duration::from_millis(10));
                continue;
            }
            // Half a line would merge with the next one, so stop accepting.
            self.broken = !full || written > 0;
            return Err(if full {
                "The app is not reading input. The line was not fully sent.".to_string()
            } else {
                format!("Application input is closed: {error}")
            });
        }
        Ok(())
    }
}

/// Line mode without echo (nothing reads the master) or signal characters.
fn configure(fd: RawFd) -> io::Result<()> {
    // SAFETY: termios is plain data that tcgetattr fills in.
    let mut terminal: libc::termios = unsafe { std::mem::zeroed() };
    // SAFETY: fd is an open terminal and terminal is writable.
    check(unsafe { libc::tcgetattr(fd, &mut terminal) })?;
    terminal.c_lflag &= !(libc::ECHO | libc::ECHONL | libc::ISIG | libc::IEXTEN);
    terminal.c_iflag &= !(libc::IXON | libc::IXOFF | libc::IMAXBEL);
    // SAFETY: fd is an open terminal and terminal was initialised above.
    check(unsafe { libc::tcsetattr(fd, libc::TCSANOW, &terminal) })
}

fn check(result: libc::c_int) -> io::Result<()> {
    if result == -1 {
        Err(io::Error::last_os_error())
    } else {
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn unread_input_is_bounded_and_never_blocks_the_caller() {
        let mut input = AppInput::open().expect("terminal");
        assert!(input.send_line(&"x".repeat(MAX_INPUT_LINE_BYTES + 1)).is_err());
        assert!(input.send_line("two\nlines").is_err());
        assert!(!input.is_broken(), "a refused line leaves input open");
        // Nothing reads the terminal, so it must fill up and then give up.
        let line = "x".repeat(MAX_INPUT_LINE_BYTES);
        let started = Instant::now();
        let error = (0..100)
            .find_map(|_| input.send_line(&line).err())
            .expect("the terminal buffer is finite");
        assert!(error.contains("not reading"), "{error}");
        assert!(started.elapsed() < Duration::from_secs(5));
    }
}
