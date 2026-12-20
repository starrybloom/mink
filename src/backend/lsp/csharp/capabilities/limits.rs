//! Request limits, restart budget, and Roslyn log directory.

use std::path::PathBuf;
use std::time::{Duration, Instant};

/// Maximum automatic restarts of the sidecar before a manual retry is required.
pub const MAX_RESTARTS_PER_MINUTE: usize = 3;
/// Rolling window over which restart attempts are counted.
pub const MAX_RESTARTS_WINDOW: Duration = Duration::from_secs(60);
/// Base delay before the first automatic restart after a crash. Each
/// subsequent automatic restart doubles the wait (1s, 2s, 4s, ...), so the
/// listener's `delaySeconds` countdown and the worker's actual wait agree.
pub const RESTART_BASE_DELAY_SECONDS: u32 = 1;
/// Parent ceiling on requests awaiting a server response.
pub const MAX_PENDING_REQUESTS: usize = 64;
/// Default per-request deadline. The UI has the same timeout plus a small grace.
pub const DEFAULT_REQUEST_TIMEOUT: Duration = Duration::from_secs(30);
/// Bound on post-initialization project loading. If Roslyn never reports
/// project readiness (or a load failure) within this window, the worker
/// surfaces `loadFailed` and waits for manual retry instead of staying
/// `loading` forever.
pub const PROJECT_LOAD_TIMEOUT: Duration = Duration::from_secs(60);

/// Whether a restart is allowed: fewer than [`MAX_RESTARTS_PER_MINUTE`]
/// attempts inside the rolling window. Used to bound automatic recovery before
/// surfacing a manual retry.
pub fn restart_allowed(attempt_times: &[Instant], now: Instant) -> bool {
    let recent = attempt_times
        .iter()
        .filter(|t| now.saturating_duration_since(**t) <= MAX_RESTARTS_WINDOW)
        .count();
    recent < MAX_RESTARTS_PER_MINUTE
}

/// Countdown in whole seconds before automatic restart `attempt` (1-based).
pub fn restart_delay_seconds(attempt: usize) -> u32 {
    let exponent = attempt.saturating_sub(1).min(5) as u32;
    RESTART_BASE_DELAY_SECONDS.saturating_mul(1u32 << exponent)
}

/// Countdown duration before automatic restart `attempt` (1-based).
pub fn restart_delay(attempt: usize) -> Duration {
    Duration::from_secs(u64::from(restart_delay_seconds(attempt)))
}

/// Out-of-workspace directory for Roslyn's extension log output.
///
/// Roslyn writes extension diagnostics and MSBuild build-host logs relative to
/// `--extensionLogDirectory`. Pointing it inside Mink's private state directory
/// keeps user repositories free of untracked log folders.
pub fn roslyn_log_dir() -> PathBuf {
    let home = std::env::var_os("HOME")
        .or_else(|| std::env::var_os("USERPROFILE"))
        .map(PathBuf::from)
        .filter(|path| path.is_absolute());
    match home {
        Some(home) => home.join(".mink").join("roslyn-logs"),
        None => std::env::temp_dir().join("mink-roslyn-logs"),
    }
}
