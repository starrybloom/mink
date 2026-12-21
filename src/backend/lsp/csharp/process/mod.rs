//! Roslyn LSP process lifecycle: spawn, blocking reader thread, writer loop,
//! initialize handshake, open-document replay after restarts, bounded automatic
//! restarts with a manual-retry path, and background pull-diagnostics
//! scheduling.
//!
//! The worker blocks on its command channel until the next request deadline or
//! pull deadline; the reader thread performs blocking protocol reads and feeds
//! frames into the same channel, so there is no busy polling.
//!
//! Modules: `budget` (restart budget), `options` (workspace/launch options),
//! `commands` (message types), `handle` (public handle), `worker` (loop and
//! state machine), `child` (process guard), `pull` (diagnostics scheduling).

mod budget;
mod child;
mod commands;
mod handle;
mod options;
mod pull;
mod recovery;
mod references;
mod usage;
mod usage_store;
mod worker;

pub const LANGUAGE: &str = "csharp";
// exposed for integration tests
pub const PROVIDER: &str = "roslyn";
const SERVICE_QUEUE: usize = 32;

pub use budget::{RestartBudget, RestartPlan};
pub use commands::{CommandControl, CommandMessage, Incoming, LoopEnd};
pub use handle::RoslynHandle;
pub use options::RoslynOptions;
pub use pull::{
    DIAGNOSTIC_PULL_DEBOUNCE, DIAGNOSTIC_PULL_QUIET, DIAGNOSTIC_PULL_RETRY_DELAY,
    DIAGNOSTIC_PULL_TIMEOUT, PullSchedule,
};
pub use recovery::{DownOutcome, wait_for_manual_retry, wait_for_restart_countdown};
pub use worker::Worker;
