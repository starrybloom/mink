//! Diagnostics reconciliation: push (`textDocument/publishDiagnostics`) and
//! pull (`textDocument/diagnostic`) reports folded into per-provider state,
//! guarded by document version, published via `LspDiagnosticsUpdated` (#64).
//!
//! TODO(milestone-11): implement.
