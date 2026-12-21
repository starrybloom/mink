//! Pull-diagnostics scheduling for one server generation.

use std::collections::BTreeMap;
use std::path::{Path, PathBuf};
use std::time::{Duration, Instant};

/// Deadline for one background pull-diagnostics request. The first pull can
/// wait on Roslyn's analyzer initialization.
pub const DIAGNOSTIC_PULL_TIMEOUT: Duration = Duration::from_secs(100);
/// Coalescing delay between a document change and its diagnostics pull.
pub const DIAGNOSTIC_PULL_DEBOUNCE: Duration = Duration::from_millis(250);
/// Delay before retrying a failed or superseded pull.
pub const DIAGNOSTIC_PULL_RETRY_DELAY: Duration = Duration::from_secs(1);
/// Diagnostics pulls yield to interactive work for this quiet window.
pub const DIAGNOSTIC_PULL_QUIET: Duration = Duration::from_secs(2);

/// Pull-diagnostics scheduling for one server generation. Pulls are debounced,
/// yield to interactive work, are cancelled when an interactive request
/// arrives, and are retried on failure or timeout.
// exposed for integration tests
pub struct PullSchedule {
    enabled: bool,
    debounce: Duration,
    retry_delay: Duration,
    quiet_delay: Duration,
    pub(super) timeout: Duration,
    due: BTreeMap<PathBuf, Instant>,
    // exposed for integration tests
    pub in_flight: BTreeMap<PathBuf, Instant>,
    last_interactive: Option<Instant>,
}

impl Default for PullSchedule {
    fn default() -> Self {
        Self::new()
    }
}

impl PullSchedule {
    // exposed for integration tests
    pub fn new() -> Self {
        Self {
            enabled: false,
            debounce: DIAGNOSTIC_PULL_DEBOUNCE,
            retry_delay: DIAGNOSTIC_PULL_RETRY_DELAY,
            quiet_delay: DIAGNOSTIC_PULL_QUIET,
            timeout: DIAGNOSTIC_PULL_TIMEOUT,
            due: BTreeMap::new(),
            in_flight: BTreeMap::new(),
            last_interactive: None,
        }
    }

    // exposed for integration tests
    pub fn enabled(&self) -> bool {
        self.enabled
    }

    // exposed for integration tests
    pub fn set_enabled(&mut self, enabled: bool) {
        self.enabled = enabled;
        if !enabled {
            self.clear_all();
        }
    }

    // exposed for integration tests
    pub fn schedule(&mut self, path: PathBuf, now: Instant) {
        if !self.enabled {
            return;
        }
        self.due.entry(path).or_insert(now + self.debounce);
    }

    // exposed for integration tests
    pub fn schedule_all(&mut self, paths: impl Iterator<Item = PathBuf>, now: Instant) {
        if !self.enabled {
            return;
        }
        for path in paths {
            self.due.insert(path, now);
        }
    }

    // exposed for integration tests
    pub fn note_interactive(&mut self, now: Instant) {
        self.last_interactive = Some(now);
    }

    // exposed for integration tests
    pub fn clear_interactive_quiet(&mut self) {
        self.last_interactive = None;
    }

    // exposed for integration tests
    pub fn may_pull(&self, now: Instant) -> bool {
        self.enabled && self.is_quiet(now)
    }

    pub(super) fn is_quiet(&self, now: Instant) -> bool {
        self.last_interactive
            .is_none_or(|at| now.saturating_duration_since(at) >= self.quiet_delay)
    }

    // exposed for integration tests
    pub fn requeue(&mut self, path: PathBuf, now: Instant) {
        self.in_flight.remove(&path);
        self.due.entry(path).or_insert(now + self.debounce);
    }

    // exposed for integration tests
    pub fn due_now(&mut self, now: Instant) -> Vec<PathBuf> {
        if !self.enabled || !self.in_flight.is_empty() {
            return Vec::new();
        }
        // Oldest first so repeated edits cannot starve the other documents.
        let Some((path, _)) = self
            .due
            .iter()
            .filter(|(_, at)| **at <= now)
            .min_by_key(|(_, at)| **at)
        else {
            return Vec::new();
        };
        let path = path.clone();
        self.due.remove(&path);
        vec![path]
    }

    // exposed for integration tests
    pub fn mark_submitted(&mut self, path: &Path, now: Instant) {
        self.in_flight.insert(path.to_path_buf(), now);
    }

    // exposed for integration tests
    pub fn finished(&mut self, path: &Path) {
        self.in_flight.remove(path);
    }

    // exposed for integration tests
    pub fn retry(&mut self, path: PathBuf, now: Instant) {
        self.in_flight.remove(&path);
        self.due.insert(path, now + self.retry_delay);
    }

    /// In-flight pulls past the timeout are rescheduled rather than silently
    /// dropping coverage.
    // exposed for integration tests
    pub fn watchdog(&mut self, now: Instant) {
        let expired: Vec<PathBuf> = self
            .in_flight
            .iter()
            .filter(|(_, at)| now.saturating_duration_since(**at) >= self.timeout)
            .map(|(path, _)| path.clone())
            .collect();
        for path in expired {
            self.retry(path, now);
        }
    }

    // exposed for integration tests
    pub fn clear_path(&mut self, path: &Path) {
        self.due.remove(path);
        self.in_flight.remove(path);
    }

    // exposed for integration tests
    pub fn clear_all(&mut self) {
        self.due.clear();
        self.in_flight.clear();
        self.last_interactive = None;
    }

    // exposed for integration tests
    pub fn next_deadline(&self, now: Instant) -> Option<Instant> {
        if !self.enabled {
            return None;
        }
        let quiet_until = self
            .last_interactive
            .map(|at| at + self.quiet_delay)
            .filter(|until| *until > now);
        let mut next: Option<Instant> = None;
        if self.in_flight.is_empty()
            && let Some(due_at) = self.due.values().min().copied()
        {
            // A due pull still has to wait for the interactive quiet window.
            next = Some(quiet_until.map_or(due_at, |until| due_at.max(until)));
        }
        for submitted in self.in_flight.values() {
            let expired = *submitted + self.timeout;
            next = Some(next.map_or(expired, |existing| existing.min(expired)));
        }
        next
    }
}
