# Mink

Mink is a native macOS IDE: a SwiftUI desktop app calling a Rust backend directly
through a C ABI.

```
src/
  backend/              Rust workspace
    lib.rs              mink-backend: single staticlib/cdylib aggregating all FFI exports
    runtime/            mink-runtime: bootstrap, shared FFI string helpers
    git/                mink-git: branch, commit, diff, stash
    lsp/                mink-lsp: typescript, csharp, razor, markdown server specs
    plugins/            mink-plugins: plugin registry
  desktop/              Swift package (SwiftPM)
    Package.swift
    ffi/include/        mink_ffi.h + module.modulemap (C module CMinkFFI)
    core/               MinkCore: Swift wrapper over the C ABI
    design-system/      MinkDesignSystem
    shared/             MinkShared
    features/           MinkFeatures (feature modules, e.g. git/)
    shell/              MinkShell (root view)
    app/                Mink executable (@main SwiftUI app + coordinator/DI)
    Tests/MinkCoreTests -> ../../../test/desktop/core/ffi  (symlink into /test)
test/                   All tests, grouped by platform/domain/feature
  backend/git/branch/   Rust integration tests
  desktop/core/ffi/     Swift tests (Swift Testing)
```

## Building and running

Requires Rust (edition 2024), Swift 6.1+ (macOS 14+), and [just](https://github.com/casey/just).

```sh
just backend      # cargo build --release --workspace --lib -> target/release/libmink_backend.a
just desktop      # builds Rust backend, then swift build
just run          # builds Rust backend, then swift run Mink
just test         # cargo test --workspace + swift test
```

You can also run the pieces directly:

```sh
cargo test --workspace
cargo build --release --workspace --lib
cd src/desktop && swift build && swift test
```

## How Rust talks to Swift

1. Each backend domain is its own Cargo package under `src/backend/<domain>/`
   with its own `*_ffi.rs` exporting `#[unsafe(no_mangle)] pub extern "C"`
   functions.
2. The root `mink-backend` crate re-exports every domain's FFI module and is
   compiled as `staticlib`, `cdylib`, and `rlib`
   (`target/release/libmink_backend.a` / `.dylib`).
3. `src/desktop/ffi/include/mink_ffi.h` declares the same C signatures.
   SwiftPM exposes it as the C module `CMinkFFI` via `module.modulemap`.
4. `MinkCore` (`src/desktop/core/ffi.swift`) wraps the raw C functions:
   converts strings, handles nulls, and always frees Rust-allocated strings with
   `mink_string_free`.
5. `Package.swift` locates `target/release` relative to the package and passes
   `-L<repo>/target/release -lmink_backend` to the linker; nothing is installed
   into `/usr/local`.

**Ownership rule:** any `char *` returned by `mink_*` is owned by the caller and
must be released with `mink_string_free`. Functions returning `char *` return
`NULL` on invalid input / unsupported values.

## Rust package layout

| Package        | Crate name     | Root file                       | Domains/features                     |
| -------------- | -------------- | ------------------------------- | ------------------------------------ |
| `mink-backend` | `mink-backend` | `src/backend/lib.rs`            | FFI aggregation (`staticlib`/`cdylib`) |
| `runtime`      | `mink-runtime` | `src/backend/runtime/lib.rs`    | `info`, `ffi_util`, `runtime_ffi`    |
| `git`          | `mink-git`     | `src/backend/git/git.rs`        | `branch`, `commit`, `diff`, `stash`  |
| `lsp`          | `mink-lsp`     | `src/backend/lsp/lsp.rs`        | `typescript`, `csharp`, `razor`, `markdown` |
| `plugins`      | `mink-plugins` | `src/backend/plugins/lib.rs`    | `plugin`, `plugins_ffi`              |

Dependency direction: domains depend only on `mink-runtime` (for FFI helpers);
the root `mink-backend` depends on the domains. Add a new domain by creating
`src/backend/<domain>/Cargo.toml`, adding it to `[workspace].members` in the root
`Cargo.toml`, and re-exporting its FFI module in `src/backend/lib.rs`.

## Tests

All tests live under the root `test/` directory, grouped by domain and feature.

### Rust

Rust tests live under `test/backend/<domain>/<feature>/` and are wired into the
owning crate's `Cargo.toml` via `[[test]]`:

```toml
[[test]]
name = "git_branch"
path = "../../../test/backend/git/branch/branch_test.rs"
```

To add a Rust test, create `test/backend/<domain>/<feature>/<name>_test.rs` and
register a matching `[[test]]` entry in `src/backend/<domain>/Cargo.toml`. Tests
for the C ABI surface live in `test/backend/ffi/smoke/smoke_test.rs` and are
registered in the root `Cargo.toml`.

### Swift

Swift tests live under `test/desktop/<layer>/<feature>/`, mirroring
`src/desktop/<layer>/<feature>/` (e.g. `test/desktop/core/ffi/FFIBridgeTests.swift`).
SwiftPM requires test target paths to be inside the package root, so
`src/desktop/Tests/<TargetName>` is a symlink to the matching folder under
`/test`. To add a Swift test:

1. Add the test file under `test/desktop/<layer>/<feature>/`.
2. Either use the existing `MinkCoreTests` symlink, or add a new `.testTarget`
   in `src/desktop/Package.swift` with `path: "Tests/<TargetName>"` and create
   the symlink `src/desktop/Tests/<TargetName> -> ../../../test/desktop/<layer>/<feature>`.

See `docs/architecture.md` for the FFI contract and adding-feature checklist.
