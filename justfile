# Build both the Rust backend and the Swift desktop package
default: all

# Build everything
all: backend desktop

# Regenerate UniFFI C header, module map, and Swift bindings from Rust
bindings:
    ./scripts/build-bindings.sh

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

# Run all Rust and Swift tests
test: test-rust test-swift

# Build the Rust backend, then launch the Mink desktop app
run: backend
    cd src/desktop && swift run Mink

# Remove Rust and Swift build artifacts
clean:
    cargo clean
    cd src/desktop && swift package clean
