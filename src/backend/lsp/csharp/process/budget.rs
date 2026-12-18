//! Bounded automatic-restart budget for the Roslyn worker.

use std::time::Instant;

use crate::csharp::capabilities::{MAX_RESTARTS_PER_MINUTE, MAX_RESTARTS_WINDOW, restart_allowed};

/// Bounded automatic-restart budget: at most three restarts in a rolling
/// 60-second window. A manual retry resets the budget.
#[derive(Debug, Default)]
pub struct RestartBudget {
    attempts: Vec<Instant>,
}

impl RestartBudget {
    pub fn new() -> Self {
        Self::default()
    }

    pub fn can_restart(&self, now: Instant) -> bool {
        restart_allowed(&self.attempts, now)
    }

    pub fn note_restart(&mut self, now: Instant) {
        self.attempts
            .retain(|attempt| now.saturating_duration_since(*attempt) <= MAX_RESTARTS_WINDOW);
        self.attempts.push(now);
    }

    pub fn remaining(&self, now: Instant) -> usize {
        let recent = self
            .attempts
            .iter()
            .filter(|attempt| now.saturating_duration_since(**attempt) <= MAX_RESTARTS_WINDOW)
            .count();
        MAX_RESTARTS_PER_MINUTE.saturating_sub(recent)
    }

    /// Manual retry path: forget the exhausted window.
    pub fn reset(&mut self) {
        self.attempts.clear();
    }
}
