//! .NET debugger backend (#115–#126, #242, #248, #250–#252, #259, #490,
//! #819, #821–#824).
//!
//! Wave 0 provides the public UniFFI contracts, the bundled-first debugger and
//! Hot Reload resolver, and module skeletons for the debugger subsystems.

use std::path::PathBuf;

use crate::tools::Inner;

pub mod breakpoints;
pub mod dap;
pub mod diagnostics_ipc;
pub mod events_timeline;
pub mod history;
pub mod hot_reload;
pub mod inspection;
pub mod memory_snapshot;
pub mod model;
pub mod processes;
pub mod profiler;
pub mod resolver;
pub mod session;

pub use model::*;

/// Workspace-scoped debugger state stored on [`Inner`].
pub(crate) struct DebugState {
    #[allow(dead_code)]
    pub(crate) workspace_path: String,
    #[allow(dead_code)]
    pub(crate) storage_dir: PathBuf,
}

impl DebugState {
    pub(crate) fn new(workspace_path: String, storage_dir: PathBuf) -> Self {
        Self {
            workspace_path,
            storage_dir,
        }
    }
}

/// Interrupted debug work collected under the workspace lock during shutdown.
pub(crate) struct DebugShutdown {
    pub(crate) interrupted: Vec<String>,
    pub(crate) events: Vec<crate::events::Event>,
}

/// Stops workspace-owned debug sessions while holding the workspace lock.
pub(crate) fn shutdown_locked(_inner: &mut Inner, _reason_suffix: &str) -> DebugShutdown {
    DebugShutdown {
        interrupted: Vec::new(),
        events: Vec::new(),
    }
}

/// Finalizes shutdown work after the workspace lock is released.
pub(crate) fn finish_shutdown(shutdown: DebugShutdown) {
    for event in shutdown.events {
        crate::events::dispatch(event);
    }
}
