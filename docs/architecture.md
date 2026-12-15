# Architecture

## Principles

- **Domain-per-package (Rust):** every domain under `src/backend/<domain>/` is
  an independent Cargo package with its own manifest and feature modules.
- **UniFFI component per domain:** each domain crate calls
  `uniffi::setup_scaffolding!()` in its entry file (`git.rs`, `lsp.rs`,
  `runtime/lib.rs`, `plugins/lib.rs`) and annotates its exported functions with
  `#[uniffi::export]`. Namespaces are per domain (`mink_git`, `mink_lsp`,
  `mink_plugins`, `mink_runtime`).
- **Root linker crate:** the root `mink-backend` crate depends on all domains,
  calls `uniffi_reexport_scaffolding!()` for each so their symbols are included,
  and is compiled as `staticlib` / `cdylib` / `rlib`.
- **Build-script binding generation:** `src/backend/build.rs` (`build =
  "src/backend/build.rs"` in root `Cargo.toml`) runs on every Cargo
  build, uses `uniffi_bindgen` in source mode (`src:<crate>`) for each domain in
  `DOMAINS`, and writes:
  - `src/desktop/ffi/c/<domain>/include/mink_<domain>FFI.h`
  - `src/desktop/ffi/c/<domain>/include/module.modulemap` (module `mink_<domain>FFI`)
  - `src/desktop/ffi/<domain>.swift`

  Files are only rewritten when their content changes. These are generated
  artifacts — never edit them by hand. Any `cargo build` (or `just bindings` /
  `just backend`) regenerates them after changing the exported Rust API.
- **Generated Swift modules per domain:** each generated Swift file
  (`ffi/<domain>.swift`) is its own SwiftPM target/module (`MinkGit`, `MinkLsp`,
  `MinkPlugins`, `MinkRuntime`) using explicit `sources` within the shared
  `ffi/` directory, depending on its matching C module (`mink_<domain>FFI`).
  Features import only the domain modules they need; there is no hand-written
  Swift FFI wrapper layer.
- **Tests live in `/test`:** Rust tests are grouped
  `test/backend/<domain>/<feature>/` and referenced from the domain crate's
  `Cargo.toml` with `[[test]]`. Swift tests mirror `src/desktop` under
  `test/desktop/<layer>/<feature>/` and are exposed to SwiftPM through symlinks
  in `src/desktop/Tests/`.

## Exported API (per-domain UniFFI components)

| Domain crate | Entry file | Exported function | Swift binding | Returns |
| --- | --- | --- | --- | --- |
| `mink-runtime` | `src/backend/runtime/lib.rs` | `runtime_init()` | `runtimeInit() -> String` | JSON metadata string |
| `mink-git` | `src/backend/git/git.rs` | `git_branch_is_valid(name: String)` | `gitBranchIsValid(name: String) -> Bool` | validity |
| `mink-git` | `src/backend/git/git.rs` | `git_commit_summary(oid: String, subject: String)` | `gitCommitSummary(oid:subject:) -> String` | `"<short-oid> <subject>"` |
| `mink-lsp` | `src/backend/lsp/lsp.rs` | `lsp_server_command(language: String)` | `lspServerCommand(language: String) -> String?` | command or `nil` |
| `mink-plugins` | `src/backend/plugins/lib.rs` | `builtin_plugin_count()` | `builtinPluginCount() -> UInt32` | count |
| `dispatch_event(event: Event)` | `dispatchEvent(event:) -> UInt32` | listeners notified |
| `schedule_demo_event()` | `scheduleDemoEvent()` | schedules a `CustomEvent` dispatch after 10s |
| `subscribe_events(listener: Arc<dyn EventListener>)` | `subscribeEvents(listener:) -> UInt64` | subscription id |
| `unsubscribe_events(subscription_id: u64)` | `unsubscribeEvents(subscriptionId:) -> Bool` | removed |
| `EventListener::on_event(event: Event)` (foreign trait) | `EventListener.onEvent(event:)` | Swift implementation |

`Event` is a typed UniFFI enum with payload records (`WorkspaceOpened`,
`GitBranchChanged`, `GitCommitCreated`, `LspServerStateChanged`,
`LspDiagnosticsUpdated`, `PluginEvent`, `CustomEvent`). Rust-side listeners use
`mink_runtime::events::{subscribe, unsubscribe, dispatch}` / `EventBus` and
`IntoEvent` to dispatch payloads directly; Swift-side consumers use
`EventService` in `MinkFeatures` with generic `subscribe(SomePayload.self)` /
`dispatch(payload)` helpers or the raw `BackendEvent` enum. Callbacks execute
synchronously on the dispatching thread, so Swift handlers should hop to
`@MainActor` for UI work.

Rules:

1. Put exported functions in the owning domain crate and annotate them with
   `#[uniffi::export]`; never expose raw pointers, `CString`, or `unsafe`
   through UniFFI.
2. Use UniFFI-supported types (`String`, numeric types, `bool`, `Option`,
   `Result`, `Vec`, records/enums with `#[derive(uniffi::Record)]` /
   `#[derive(uniffi::Enum)]`, errors with `#[derive(uniffi::Error)]`).
3. UniFFI owns memory management across the boundary — no manual
   `mink_string_free`.
4. After editing exported functions/types, run any Cargo build (or `just
   bindings`) and commit the regenerated files. `build.rs` rewrites them on
   every build when their content changes.
5. Call the generated Swift function from the owning domain's module (e.g.
   `import MinkGit; gitBranchIsValid(name:)`).

## Build flow

```
cargo build --release --workspace   (also `just bindings`)
  -> src/backend/build.rs (root mink-backend) runs uniffi_bindgen from Rust sources
    -> src/desktop/ffi/c/<domain>/include/mink_<domain>FFI.h + module.modulemap
    -> src/desktop/ffi/<domain>.swift
  -> target/release/libmink_backend.a
  -> target/release/libmink_backend.dylib

swift build (in src/desktop)
  -> mink_gitFFI / mink_lspFFI / mink_pluginsFFI / mink_runtimeFFI (C modules)
  -> MinkGit / MinkLsp / MinkPlugins / MinkRuntime (generated Swift modules)
  -> MinkFeatures / MinkDesignSystem / MinkShell / Mink executable
     (link -L<repo>/target/release -lmink_backend)
```

`Package.swift` computes `<repo>/target/release` from `#filePath`, so no
`/usr/local` install or pkg-config step is needed. Run `just backend` (or
`just desktop`) before a bare `swift build`/`swift test`.

In Xcode, the shared scheme
`src/desktop/.swiftpm/xcode/xcshareddata/xcschemes/Mink.xcscheme` runs
`scripts/build-bindings.sh` as a Build Pre-action. That script runs
`cargo build --release --workspace`, whose `build.rs` regenerates the UniFFI
bindings before Swift compiles. It adds `~/.cargo/bin`, `/opt/homebrew/bin`,
and `/usr/local/bin` to `PATH` because Xcode GUI builds may start with a
minimal environment.

## Adding a backend domain

Discovery is convention-based: a package at `src/backend/<domain>/` named
`mink-<domain>` with an `uniffi` dependency is auto-detected.

1. Create `src/backend/<domain>/Cargo.toml` with package name
   `mink-<domain>`, `[lib] path = "<domain>.rs"` (or `lib.rs`), and
   `uniffi = "0.33.0"`; the workspace glob `members = ["src/backend/*"]`
   includes it automatically.
2. In the entry file call `uniffi::setup_scaffolding!()` and annotate exported
   functions with `#[uniffi::export]`; feature modules live as
   `src/backend/<domain>/<feature>/mod.rs`. Entry files may be named
   `<domain>.rs` or `lib.rs`.
3. Add `mink-<domain> = { path = "src/backend/<domain>" }` to the root
   `Cargo.toml` `[dependencies]` and
   `mink_<domain>::uniffi_reexport_scaffolding!();` to `src/backend/lib.rs`
   (Cargo has no wildcard path dependencies; `build.rs` warns if missing).
4. Run any Cargo build. `build.rs` auto-discovers the domain and generates
   `ffi/c/<domain>/include/mink_<domain>FFI.h` + `module.modulemap`, the C stub
   `ffi/c/<domain>/ffi.c`, and `ffi/<domain>.swift`.
5. `Package.swift` auto-discovers the generated files and creates the C target
   `mink_<domain>FFI` and Swift module `Mink<Domain>` (PascalCase), wiring them
   into the app/test targets. Reload the package in Xcode if it is open.
6. Import the domain's Swift module (e.g. `Mink<Domain>`) where you call the
   generated functions.
7. Add tests under `test/backend/<domain>/<feature>/` and register `[[test]]`
   entries; extend `test/backend/ffi/uniffi_api/api_test.rs` for the API surface.

## Adding a Swift feature

1. Create `src/desktop/features/<feature>/{models,services,view-models,views}/`.
2. Call generated functions from a service in `MinkFeatures`, importing only the
   domain modules it needs (e.g. `MinkGit`, `MinkLsp`).
3. Add the view to `MinkShell/RootView.swift` (or add a new target to
   `Package.swift` if it should be independently testable).
4. Add Swift tests under `test/desktop/<layer>/<feature>/`. SwiftPM requires
   target paths inside the package root, so create a test target in
   `Package.swift` with `path: "Tests/<TargetName>"` and symlink that directory
   to `../../../test/desktop/<layer>/<feature>` in git.
