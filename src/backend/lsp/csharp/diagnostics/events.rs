//! Language-server lifecycle event dispatch.

use mink_runtime::events::{LspServerState, LspServerStateChanged, dispatch};

/// Emit a language-server lifecycle transition on the runtime event bus.
pub fn dispatch_server_state(language: &str, state: LspServerState) {
    dispatch(LspServerStateChanged {
        language: language.to_string(),
        state,
    });
}
