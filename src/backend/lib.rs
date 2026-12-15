//! `mink-backend` — the single C ABI surface consumed by the Swift desktop app.
//!
//! Every domain crate lives in its own package under `src/backend/<domain>`
//! and owns its `*_ffi.rs` exports. This crate aggregates them into one
//! `staticlib`/`cdylib` (`libmink_backend.a` / `libmink_backend.dylib`), whose
//! declarations are mirrored in `src/desktop/ffi/include/mink_ffi.h`.

pub use mink_git::git_ffi::*;
pub use mink_lsp::lsp_ffi::*;
pub use mink_plugins::plugins_ffi::*;
pub use mink_runtime::runtime_ffi::*;
