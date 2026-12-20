//! Live language-service events exposed to Swift through a callback interface.
//!
//! The Swift side implements [`LanguageListener`] to receive project/server
//! lifecycle states (`loading`, `ready`, `restarting`, `failed`,
//! `loadFailed`) and per-document diagnostics with UTF-16 zero-based ranges.

mod diagnostic;
mod events;
mod load;

pub use diagnostic::LanguageDiagnostic;
pub use events::{
    LANGUAGE_LISTENER_STATES, LanguageEvents, LanguageListener, STATE_ACTIVITY, STATE_FAILED,
    STATE_LOAD_FAILED, STATE_LOADING, STATE_READY, STATE_RESTARTING,
};
pub use load::{LoadPhase, LoadState};
