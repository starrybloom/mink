# Build both the Rust backend and the Swift desktop package
default: all

# Build everything
all: backend desktop

# Regenerate UniFFI C header, module map, and Swift bindings from Rust
bindings:
    ./scripts/build-bindings.sh

# Bundle the self-contained Roslyn language server into the app resources
roslyn:
    ./scripts/provision-roslyn.sh

# Bundle native companion language servers (tsgo, postgres-language-server, sqls)
companion-tools:
    ./scripts/provision-companion-tools.sh --fetch --require tsgo --require postgres-language-server --require sqls

# Bundle the netcoredbg debugger (and sibling runtime/DLL files)
netcoredbg:
    ./scripts/provision-netcoredbg.sh --fetch

# Build the offline Hot Reload startup hook and delta helper
hot-reload:
    ./scripts/provision-hot-reload.sh

# Bundle all language servers, debugger, and Hot Reload helpers
tools: roslyn companion-tools netcoredbg hot-reload

# Build a single self-contained Mink.app with all bundled language servers
bundle:
    ./scripts/bundle-app.sh

# Build libmink_backend.a (staticlib) + libmink_backend.dylib (cdylib) and bindings
backend: bindings

# Build the Rust backend, then the Swift package
desktop: backend
    cd src/desktop && swift build

# Run Rust tests
test-rust:
    cargo test --workspace

# Build the Rust backend, then run Swift tests
test-swift: backend
    cd src/desktop && swift test

# Run functional checks without rendering visual references
test-fast: test-rust backend
    cd src/desktop && swift test --skip 'VisualTests|VisualHarnessTests'

# Run a keyboard walkthrough in disposable app windows on macOS
test-native: desktop
    swift scripts/desktop-smoke.swift "$PWD/src/desktop/.build/debug/Mink"

# Run all Rust and Swift tests
test: test-rust test-swift

# Build the Rust backend, then launch the Mink desktop app
run: backend
    cd src/desktop && swift run Mink

# Remove Rust and Swift build artifacts
clean:
    cargo clean
    cd src/desktop && swift package clean
