//! Foreign callback interface and active-listener sink for live events.

use std::fmt;
use std::sync::Arc;
use std::sync::atomic::{AtomicBool, Ordering};

use super::diagnostic::LanguageDiagnostic;

/// Lifecycle states passed to [`LanguageListener::status`].
pub const STATE_LOADING: &str = "loading";
pub const STATE_READY: &str = "ready";
pub const STATE_RESTARTING: &str = "restarting";
pub const STATE_FAILED: &str = "failed";
pub const STATE_LOAD_FAILED: &str = "loadFailed";

/// Background work is independent of the server lifecycle. Empty detail clears it.
pub const STATE_ACTIVITY: &str = "activity";

/// Every status state the Rust side can emit.
pub const LANGUAGE_LISTENER_STATES: [&str; 6] = [
    STATE_ACTIVITY,
    STATE_LOADING,
    STATE_READY,
    STATE_RESTARTING,
    STATE_FAILED,
    STATE_LOAD_FAILED,
];

/// Listener implemented by the foreign side (Swift) for one C# session.
///
/// Callbacks run synchronously on the worker thread; hop to the main actor
/// before touching UI state.
///
/// * `status(state, detail, attempt, delay_seconds)` reports activity or lifecycle
///   transitions. `state` is one of [`LANGUAGE_LISTENER_STATES`]. `attempt` is
///   0 for the first launch and the 1-based automatic-restart number after a
///   crash; `delay_seconds` is the countdown before the next spawn while
///   `state == "restarting"` and 0 otherwise.
/// * `diagnostics(path, version, items)` replaces that document's diagnostics
///   from this service. An empty `items` list clears them (empty server report
///   or document close). `version` is the document version the report belongs
///   to, matching the last `syncDocument` version whenever known.
#[uniffi::export(with_foreign)]
pub trait LanguageListener: Send + Sync {
    fn status(&self, state: String, detail: String, attempt: u32, delay_seconds: u32);
    fn diagnostics(&self, path: String, version: i64, items: Vec<LanguageDiagnostic>);
}

/// Optional listener plus an active flag. Deactivating the sink drops late
/// callbacks from a session that is shutting down or being replaced.
pub struct LanguageEvents {
    listener: Option<Arc<dyn LanguageListener>>,
    active: AtomicBool,
}

impl fmt::Debug for LanguageEvents {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("LanguageEvents")
            .field("has_listener", &self.listener.is_some())
            .field("active", &self.is_active())
            .finish()
    }
}

impl LanguageEvents {
    pub fn new(listener: Option<Arc<dyn LanguageListener>>) -> Self {
        Self {
            listener,
            active: AtomicBool::new(true),
        }
    }

    pub fn none() -> Self {
        Self::new(None)
    }

    pub fn has_listener(&self) -> bool {
        self.listener.is_some()
    }

    /// Silence the sink. Called before a session stops so callbacks from a
    /// previous project or server generation can never reach a new listener.
    pub fn deactivate(&self) {
        self.active.store(false, Ordering::Release);
    }

    pub fn is_active(&self) -> bool {
        self.active.load(Ordering::Acquire)
    }

    pub fn status(&self, state: &str, detail: &str, attempt: u32, delay_seconds: u32) {
        if let Some(listener) = &self.listener
            && self.is_active()
        {
            listener.status(
                state.to_string(),
                detail.to_string(),
                attempt,
                delay_seconds,
            );
        }
    }

    pub fn diagnostics(&self, path: String, version: i64, items: Vec<LanguageDiagnostic>) {
        if let Some(listener) = &self.listener
            && self.is_active()
        {
            listener.diagnostics(path, version, items);
        }
    }
}
