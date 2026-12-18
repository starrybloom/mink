//! Roslyn LSP client: wire protocol, session state, capability negotiation,
//! request building, process lifecycle, and diagnostics reconciliation.
//!
//! This module ports the reference implementation from the `mink` POC
//! (`crates/lsp/src`) onto the Mink native backend. It is headless: no UI, no
//! Swift dependency. The production worker is wired in `process.rs`; the
//! session state machine lives in `session.rs`.

pub mod capabilities;
pub mod diagnostics;
pub mod process;
pub mod protocol;
pub mod requests;
pub mod session;
