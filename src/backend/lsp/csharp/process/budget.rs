//! Bounded automatic-restart budget for the Roslyn worker.

use std::time::Instant;

use crate::csharp::capabilities::{
    MAX_RESTARTS_PER_MINUTE, MAX_RESTARTS_WINDOW, restart_allowed, restart_delay_seconds,
};

/// One scheduled automatic restart: its 1-based attempt number and the
/// visible countdown before the next spawn.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct RestartPlan {
    pub attempt: u32,
    pub delay_seconds: u32,
}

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

    /// Automatic restarts already counted inside the rolling window.
    pub fn attempts_in_window(&self, now: Instant) -> usize {
        self.attempts
            .iter()
            .filter(|attempt| now.saturating_duration_since(**attempt) <= MAX_RESTARTS_WINDOW)
            .count()
    }

    /// 1-based number of the next automatic restart.
    pub fn next_attempt(&self, now: Instant) -> usize {
        self.attempts_in_window(now) + 1
    }

    pub fn remaining(&self, now: Instant) -> usize {
        MAX_RESTARTS_PER_MINUTE.saturating_sub(self.attempts_in_window(now))
    }

    /// Reserve the next automatic restart if the budget allows one. Returns
    /// the attempt number and countdown to report in the `restarting` status.
    pub fn plan_restart(&mut self, now: Instant) -> Option<RestartPlan> {
        if !self.can_restart(now) {
            return None;
        }
        let attempt = self.next_attempt(now);
        let delay_seconds = restart_delay_seconds(attempt);
        self.note_restart(now);
        Some(RestartPlan {
            attempt: attempt as u32,
            delay_seconds,
        })
    }

    /// Manual retry path: forget the exhausted window.
    pub fn reset(&mut self) {
        self.attempts.clear();
    }
}
