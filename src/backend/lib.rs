//! `mink-backend` — links the per-domain UniFFI components into one library
//! consumed by the Swift desktop app.
//!
//! Each domain crate under `src/backend/<domain>` declares its own UniFFI
//! exports at its entry point. This crate forces their scaffolding symbols to
//! be included in the final `staticlib` / `cdylib`.

mink_git::uniffi_reexport_scaffolding!();
mink_lsp::uniffi_reexport_scaffolding!();
mink_plugins::uniffi_reexport_scaffolding!();
mink_runtime::uniffi_reexport_scaffolding!();
