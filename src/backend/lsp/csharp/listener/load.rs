//! Project/server load state per worker attempt.

use super::events::{LanguageEvents, STATE_LOAD_FAILED, STATE_LOADING, STATE_READY};

/// Load phase of the current worker attempt.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Default)]
pub enum LoadPhase {
    #[default]
    Loading,
    Ready,
    LoadFailed,
}

/// Tracks the current attempt number and load phase, emitting at most one
/// `ready` or `loadFailed` transition per attempt.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Default)]
pub struct LoadState {
    phase: LoadPhase,
    attempt: u32,
}

impl LoadState {
    pub fn new(attempt: u32) -> Self {
        Self {
            phase: LoadPhase::Loading,
            attempt,
        }
    }

    pub fn attempt(&self) -> u32 {
        self.attempt
    }

    pub fn phase(&self) -> LoadPhase {
        self.phase
    }

    pub fn set_attempt(&mut self, attempt: u32) {
        self.attempt = attempt;
    }

    /// Start a new attempt: reset the phase to loading and emit `loading`.
    pub fn begin_loading(&mut self, events: &LanguageEvents, detail: &str) {
        self.phase = LoadPhase::Loading;
        events.status(STATE_LOADING, detail, self.attempt, 0);
    }

    /// Emit `ready` only once per attempt while still loading. Later
    /// notifications (a duplicate projectInitializationComplete, or a late
    /// notification after loadFailed) are ignored.
    pub fn mark_ready(&mut self, events: &LanguageEvents, detail: &str) -> bool {
        if self.phase != LoadPhase::Loading {
            return false;
        }
        self.phase = LoadPhase::Ready;
        events.status(STATE_READY, detail, self.attempt, 0);
        true
    }

    /// Emit `loadFailed` only while loading; a completed analysis stays ready.
    pub fn mark_load_failed(&mut self, events: &LanguageEvents, detail: &str) -> bool {
        if self.phase != LoadPhase::Loading {
            return false;
        }
        self.phase = LoadPhase::LoadFailed;
        events.status(STATE_LOAD_FAILED, detail, self.attempt, 0);
        true
    }
}
