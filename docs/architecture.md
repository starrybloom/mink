# Architecture

## Principles

- **Domain-per-package (Rust):** every domain under `src/backend/<domain>/` is
  an independent Cargo package with its own manifest and feature modules.
- **One C ABI boundary:** only `mink-backend` is compiled as `staticlib` /
  `cdylib`; it re-exports `#[unsafe(no_mangle)] extern "C"` functions from each
  domain's `*_ffi.rs`.
- **Hand-written C header:** `src/desktop/ffi/include/mink_ffi.h` mirrors the C
  ABI; SwiftPM exposes it as the Clang module `CMinkFFI`. Update the header
  whenever you add or change an exported function.
- **Single Swift wrapper:** `MinkCore` (`src/desktop/core/ffi.swift`) is the
  only Swift code that imports `CMinkFFI`. Features depend on `MinkCore`, never
  on the raw C module.
- **Tests live in `/test`:** Rust tests are grouped
  `test/backend/<domain>/<feature>/` and referenced from the domain crate's
  `Cargo.toml` with `[[test]]`. Swift tests mirror `src/desktop` under
  `test/desktop/<layer>/<feature>/` and are exposed to SwiftPM through symlinks
  in `src/desktop/Tests/`.

## FFI contract

| C function | Returns | Ownership |
| --- | --- | --- |
| `mink_runtime_init()` | JSON metadata string | caller frees with `mink_string_free` |
| `mink_string_free(ptr)` | — | null-safe no-op |
| `mink_git_branch_is_valid(name)` | `1` valid / `0` invalid or null | value |
| `mink_git_commit_summary(oid, subject)` | `"<short-oid> <subject>"` or `NULL` | caller frees |
| `mink_lsp_server_command(language)` | command or `NULL` when unsupported | caller frees |
| `mink_plugins_builtin_count()` | count | value |

Rules:

1. All `char *` outputs are allocated by Rust (`CString::into_raw`) and must be
   released exactly once with `mink_string_free`.
2. All `const char *` inputs are borrowed for the duration of the call only.
3. Null or invalid-UTF-8 input never panics across the FFI boundary; functions
   return `0` or `NULL`.
4. Use `#[unsafe(no_mangle)]` (Rust 2024 edition) and `std::os::raw::c_char`.
5. Keep the header declarations, `mink_*` symbol names, and `MinkCore` wrappers
   in sync.

## Build flow

```
cargo build --release --workspace --lib
  -> target/release/libmink_backend.a
swift build (in src/desktop)
  -> CMinkFFI (Clang module from mink_ffi.h + module.modulemap)
  -> MinkCore (Swift wrapper, links -L<repo>/target/release -lmink_backend)
  -> MinkFeatures / MinkDesignSystem / MinkShell / Mink executable
```

`Package.swift` computes `<repo>/target/release` from `#filePath`, so no
`/usr/local` install or pkg-config step is needed. Run `just backend` (or
`just desktop`) before a bare `swift build`/`swift test`.

## Adding a backend domain

1. Create `src/backend/<domain>/Cargo.toml` with `[lib] path = "<domain>.rs"` (or
   `lib.rs`), depending on `mink-runtime` if you need `ffi_util`.
2. Create feature modules as `src/backend/<domain>/<feature>/mod.rs`.
3. Add `src/backend/<domain>/<domain>_ffi.rs` exporting `extern "C"` functions.
4. Add the package to `[workspace].members` and `default-members` in root
   `Cargo.toml`, and add the `mink-<domain>` path dependency + `pub use` in
   `src/backend/lib.rs`.
5. Declare the new functions in `src/desktop/ffi/include/mink_ffi.h`.
6. Wrap them in `src/desktop/core/ffi.swift` (`MinkFFI`).
7. Add tests under `test/backend/<domain>/<feature>/` and register `[[test]]`
   entries.

## Adding a Swift feature

1. Create `src/desktop/features/<feature>/{models,services,view-models,views}/`.
2. Call `MinkFFI` from a service in `MinkFeatures` (which depends on `MinkCore`).
3. Add the view to `MinkShell/RootView.swift` (or add a new target to
   `Package.swift` if it should be independently testable).
4. Add Swift tests under `test/desktop/<layer>/<feature>/`. SwiftPM requires
   target paths inside the package root, so create a test target in
   `Package.swift` with `path: "Tests/<TargetName>"` and symlink that directory
   to `../../../test/desktop/<layer>/<feature>` in git.
