//! Diagnostics reconciliation and language-server lifecycle events.

#[allow(clippy::module_inception)]
mod diagnostics;
mod events;

pub use diagnostics::{DiagnosticsReconciler, DiagnosticsSummary, ReportRejection};
pub use events::dispatch_server_state;
