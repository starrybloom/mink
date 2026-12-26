# Mink

Mink is a native macOS IDE: a SwiftUI desktop app calling a Rust backend through
UniFFI-generated C and Swift bindings.

```
src/
  backend/              Rust workspace
    lib.rs              mink-backend: links the per-domain UniFFI components
    build.rs            Cargo build script: regenerates UniFFI bindings on every build
    runtime/            mink-runtime: UniFFI component (runtime_init) + info
    git/                mink-git: UniFFI component (branch/commit/diff/stash)
    lsp/                mink-lsp: UniFFI component (lsp_server_command) + language specs
    plugins/            mink-plugins: UniFFI component (builtin_plugin_count) + registry
  desktop/              Swift package (SwiftPM)
    Package.swift
    ffi/c/{git,lsp,plugins,runtime}/include/
                        GENERATED per-domain header + module.modulemap (mink_<domain>FFI)
    ffi/c/{git,lsp,plugins,runtime}/ffi.c
                        C stub translation units (for Xcode object output)
    ffi/{git,lsp,plugins,runtime}.swift
                        GENERATED Swift bindings: targets MinkGit, MinkLsp,
                        MinkPlugins, MinkRuntime (do not edit; each target uses
                        explicit `sources` within the shared ffi/ directory)
    design-system/      MinkDesignSystem
    shared/             MinkShared
    features/           MinkFeatures (feature modules, e.g. git/)
    shell/              MinkShell (root view)
    app/                Mink executable (@main SwiftUI app + coordinator/DI)
    Tests/MinkBackendTests -> ../../../test/desktop  (symlink into /test)
scripts/
  build-bindings.sh     Release build wrapper used by `just bindings` and Xcode

test/                   All tests, grouped by platform/domain/feature
  backend/git/branch/   Rust integration tests
  desktop/ffi/backend/  Swift FFI tests (Swift Testing)
  desktop/features/events/ Swift EventService tests
```

## Building and running

Requires Rust (edition 2024), Swift 6.1+ (macOS 14+), and [just](https://github.com/casey/just).

The bundled .NET debugger is netcoredbg **3.2.0-1092**, SHA256-pinned in
`tools/bundled-tools.lock.json`. Samsung supplies only an **arm64 macOS** artifact
for this release. `scripts/provision-netcoredbg.sh` and `scripts/bundle-app.sh`
bundle it on Apple Silicon and omit it on Intel macOS, including stale resource
copies. Apple Silicon packaging retains architecture, `otool -L`, and signing
checks. Downloads happen only when provisioning explicitly uses `--fetch`, never
at app startup.

On Intel macOS (`x86_64`), supply a compatible macOS x64 debugger by setting
`NETCOREDBG_PATH` to the executable or its containing directory, or placing
`netcoredbg` on `PATH`. Mink checks these in that order, skips incompatible Mach-O
architectures without executing them, and reports setup guidance through the
existing Debugger Unavailable state (#29). Choose **Retry Check** to rescan after
setup; environment changes must be visible to the Mink process (relaunch when
changing its inherited environment). **Run Without Debugger** remains available
and normal Run has no debugger dependency. Intel resolution ignores bundled and
cached adapters because this release's bundled macOS adapter cannot run there.

```sh
just bindings     # build Rust workspace (build.rs regenerates UniFFI bindings)
just backend      # same as `just bindings` (alias)
just desktop      # builds Rust backend + bindings, then swift build
just run          # builds Rust backend + bindings, then swift run Mink
just test-fast    # Rust and Swift functional tests, skipping visual suites
just test-native  # macOS GUI smoke test, requires terminal Accessibility access
just test         # cargo test --workspace + swift test, including visual suites
```

`cargo build` itself regenerates the UniFFI C headers and Swift bindings via the
`src/backend/build.rs` (wired via `build = "src/backend/build.rs"` in
`Cargo.toml`), so `cargo build --release --workspace` (or plain `cargo build`)
is enough to refresh them.

**Xcode:** open `src/desktop/Package.swift`. The shared scheme
`src/desktop/.swiftpm/xcode/xcshareddata/xcschemes/Mink.xcscheme` has a Build
Pre-action that runs `scripts/build-bindings.sh` (which runs
`cargo build --release --workspace`, triggering `build.rs`) before Swift
compiles, so building/running/testing from Xcode keeps generated bindings in
sync automatically.

You can also run the pieces directly:

```sh
cargo test --workspace
cargo build --release --workspace
cd src/desktop && swift build && swift test
```

## How Rust talks to Swift (UniFFI)

1. Each domain crate under `src/backend/<domain>/` is its own UniFFI component:
   its entry file (`git.rs`, `lsp.rs`, `runtime/lib.rs`, `plugins/lib.rs`) calls
   `uniffi::setup_scaffolding!()` and annotates exported functions with
   `#[uniffi::export]`.
2. The root `mink-backend` crate depends on all domains and calls
   `uniffi_reexport_scaffolding!()` for each one so their symbols are included
   in the final `staticlib`/`cdylib` (`target/release/libmink_backend.a` /
   `.dylib`).
3. `src/backend/build.rs` runs on every Cargo build, invokes `uniffi_bindgen` in
   source mode (`src:<crate>`) for each domain, and writes the per-domain
   generated files (copying only when content changed):
   - `src/desktop/ffi/c/<domain>/include/mink_<domain>FFI.h`
   - `src/desktop/ffi/c/<domain>/include/module.modulemap`
   - `src/desktop/ffi/<domain>.swift`
4. SwiftPM targets: one C module per domain (`mink_gitFFI`, `mink_lspFFI`,
   `mink_pluginsFFI`, `mink_runtimeFFI`) and one generated Swift module per
   domain (`MinkGit`, `MinkLsp`, `MinkPlugins`, `MinkRuntime`). Features import
   only the domain modules they need (e.g. `GitService` imports `MinkGit`,
   `MinkLsp`, `MinkPlugins`).
5. `Package.swift` locates `target/release` relative to the package and passes
   `-L<repo>/target/release -lmink_backend` to the linker; nothing is installed
   into `/usr/local`.

**Adding/changing a Rust function exposed to Swift:** annotate it with
`#[uniffi::export]` in the owning domain crate, build with Cargo (or `just
bindings`), and call the generated Swift function from that domain's module
(e.g. `import MinkGit; gitBranchIsValid(name:)`). Do not edit generated files
(`ffi/c/**`, `ffi/*.swift`) by hand — `build.rs` regenerates them on every
Cargo build.

## Event system (Rust ↔ Swift)

A lightweight in-process pub/sub bus in `mink-runtime` lets either side dispatch
and listen for **typed events**. `Event` is a UniFFI enum with a typed payload
record per variant: `WorkspaceOpened`, `GitBranchChanged`, `GitCommitCreated`,
`LspServerStateChanged`, `LspDiagnosticsUpdated`, `PluginEvent`, plus a
`CustomEvent` escape hatch for dynamic events.

- **Rust API** (`mink_runtime::events`): `Event`, payload records,
  `IntoEvent` (dispatch a payload directly), `EventBus`, `subscribe`,
  `unsubscribe`, `dispatch`, `listener_count`; the global bus backs the UniFFI
  exports. Rust listeners match on the enum:
  `if let Event::GitBranchChanged(payload) = event { ... }`.
- **UniFFI exports** (generated into `MinkRuntime`): `dispatchEvent(event:)`,
  `subscribeEvents(listener:)`, `unsubscribeEvents(subscriptionId:)`, the
  `Event` enum, payload records, and the foreign `EventListener` protocol
  (`onEvent(event:)`).
- **Swift API** (`MinkFeatures`): `EventService` wraps the generated functions
  with both raw and typed generics:
  - `service.subscribe { event in ... }` — all events (`BackendEvent` enum)
  - `service.subscribe(GitBranchChanged.self) { payload in ... }` — only that
    payload type
  - `service.dispatch(GitBranchChanged(repoPath:..., branch:...))` or
    `service.dispatch(event)` for a raw `Event`
  - `service.unsubscribe(subscription)`

Payload types are re-exported by `MinkFeatures` (e.g. `GitBranchChanged`,
`WorkspaceOpened`, `LspServerStateChanged`), so features can use them without
importing `MinkRuntime`.

Both directions are supported: Swift can dispatch and Rust listeners receive it,
and Rust can dispatch while Swift listeners receive callbacks. Listener callbacks
run synchronously on the dispatching thread — hop to `@MainActor` before updating
SwiftUI state.

**Demo:** on launch, `AppCoordinator` subscribes to `CustomEvent` and calls
`MinkRuntime.scheduleDemoEvent()`. The Rust backend sleeps 10 seconds on a
background thread, then dispatches
`CustomEvent { name: "demo.timer", payload: "Hello from Rust after 10 seconds!" }`;
the SwiftUI shell displays the message in the sidebar. (Uses `std::thread`, no
Tokio required.)

## Rust package layout

| Package        | Crate name     | Root file                       | Domains/features                     |
| -------------- | -------------- | ------------------------------- | ------------------------------------ |
| `mink-backend` | `mink-backend` | `src/backend/lib.rs`            | links domain UniFFI components       |
| `runtime`      | `mink-runtime` | `src/backend/runtime/lib.rs`    | UniFFI (`runtime_init`), `info`      |
| `git`          | `mink-git`     | `src/backend/git/git.rs`        | UniFFI (`git_branch_is_valid`, `git_commit_summary`), `branch`, `commit`, `diff`, `stash` |
| `lsp`          | `mink-lsp`     | `src/backend/lsp/lsp.rs`        | UniFFI (`lsp_server_command`), `typescript`, `csharp`, `razor`, `markdown` |
| `plugins`      | `mink-plugins` | `src/backend/plugins/lib.rs`    | UniFFI (`builtin_plugin_count`), `plugin` |

Domain crates have no dependency on each other, and discovery is
convention-based. A crate at `src/backend/<domain>/` whose `Cargo.toml` has
package name `mink-<domain>` and an `uniffi` dependency is picked up
automatically:

1. Write its entry file (`<domain>.rs` or `lib.rs`) with
   `uniffi::setup_scaffolding!()` and `#[uniffi::export]` functions, and
   feature modules as `src/backend/<domain>/<feature>/mod.rs`.
2. The workspace glob `members = ["src/backend/*"]` includes the new crate.
3. `build.rs` discovers it on the next Cargo build and generates
   `src/desktop/ffi/c/<domain>/include/mink_<domain>FFI.h`,
   `module.modulemap`, a stub `ffi.c`, and
   `src/desktop/ffi/<domain>.swift`.
4. `Package.swift` scans `src/desktop/ffi/` and automatically creates the C
   target `mink_<domain>FFI` and the Swift module `Mink<Domain>` (PascalCase
   domain name), adding both to the build graph.

The only manual Cargo wiring left (Cargo has no wildcard path dependencies) is
adding `mink-<domain> = { path = "src/backend/<domain>" }` to the root
`[dependencies]` and `mink_<domain>::uniffi_reexport_scaffolding!();` to
`src/backend/lib.rs` so its symbols are linked into `libmink_backend`. `build.rs`
emits `cargo:warning=` messages if either is missing. After `cargo build`,
reload the package in Xcode if it is already open so the new target appears.

## Rust file layout

Inside a domain crate, break the code into **small, single-concern files grouped
into folders by sub-domain**. One file holds one primary type or one specific
scope (a domain object, a wire protocol, a state machine); a folder groups the
files that together implement one concern. Keep the UniFFI entry file
(`<domain>.rs` or `lib.rs`) thin — just `uniffi::setup_scaffolding!()`, the
`#[uniffi::export]` functions, and the `pub mod` declarations.

Why: small files stay readable and reviewable, each change is scoped to one
concern, and the tests mirror the same folders so they are trivial to find.

The `mink-lsp` `csharp` module is the reference layout — the C# language service
(the Roslyn client) is one `csharp` module split by concern:

```
src/backend/lsp/csharp/
  mod.rs             declares submodules; re-exports the public types
  spec.rs            ServerSpec descriptor + server constants
  resolver.rs        Roslyn launch-command resolution
  protocol/          LSP wire protocol
    message.rs       Message enum
    framing.rs       Content-Length frame reading/writing
    client.rs        LspClient (request/cancel/poll)
  session/           language-session state machine
    session.rs       LanguageSession
    document.rs      OpenDocument, TextSync
    request.rs       RequestSpec, PendingRequest
  capabilities/      server capability negotiation
    capabilities.rs  LanguageCapabilities + client_capabilities
    methods.rs       LSP method-name constants
    limits.rs        request/restart limits
  requests/          request param builders + position helpers
    types.rs         Position, Range, Diagnostic
    params.rs        didOpen/didChange/initialize/… params
    uri.rs           file_uri / uri_path
    position.rs      UTF-8 ↔ UTF-16 conversion, incremental diff
  process/           Roslyn process lifecycle
    budget.rs        RestartBudget
    options.rs       RoslynOptions
    commands.rs      command/event enums
    handle.rs        RoslynHandle (public entry point)
    worker.rs        Worker run loop + message handling
    child.rs         child-process guard + env
    pull.rs          pull-diagnostics scheduler
  diagnostics/       diagnostics reconciliation
    diagnostics.rs   DiagnosticsReconciler
    events.rs        server-state event dispatch
```

Rules of thumb:

1. **One primary type or one scope per file.** When a file grows a second
   distinct responsibility, split it (e.g. `session.rs` was split into
   `session`, `document`, and `request`).
2. **Group by sub-domain folders, not by technical layer or one flat directory.**
   A folder is a cohesive concern (`protocol`, `session`, `process`).
3. **Each folder has a `mod.rs`** that declares its submodules and re-exports the
   public types, so callers import a stable path (`csharp::process::RoslynHandle`)
   rather than reaching into internals.
4. **Keep the entry file thin** — module declarations and the `#[uniffi::export]`
   surface only; no engine logic lives there.
5. **Mirror the layout in tests** — `src/backend/<domain>/<folder>/<file>.rs` has
   its tests at `test/backend/<domain>/<folder>/<file>_test.rs`, wired with a
   `[[test]]` entry in the crate's `Cargo.toml` (see [Tests](#tests)).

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
for the UniFFI API surface live in `test/backend/ffi/uniffi_api/api_test.rs`
and are registered in the root `Cargo.toml`.

### Swift

Swift tests live under `test/desktop/<layer>/<feature>/`, mirroring
`src/desktop/<layer>/<feature>/` (e.g. `test/desktop/ffi/backend/FFIBridgeTests.swift`).
SwiftPM requires test target paths to be inside the package root, so
`src/desktop/Tests/<TargetName>` is a symlink to the matching folder under
`/test`. To add a Swift test:

1. Add the test file under `test/desktop/<layer>/<feature>/`.
2. Either use the existing `MinkBackendTests` symlink, or add a new `.testTarget`
   in `src/desktop/Package.swift` with `path: "Tests/<TargetName>"` and create
   the symlink `src/desktop/Tests/<TargetName> -> ../../../test/desktop/<layer>/<feature>`.

See `docs/architecture.md` for the UniFFI contract and adding-feature checklist.
