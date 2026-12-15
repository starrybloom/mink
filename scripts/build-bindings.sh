#!/usr/bin/env bash
# Builds the Rust workspace. The root build.rs regenerates all UniFFI Swift
# bindings and C headers as part of the Cargo build.
# Used by `just bindings` and the Xcode scheme pre-action.
set -euo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

# Xcode GUI builds can start with a minimal PATH; include common tool locations.
export PATH="$HOME/.cargo/bin:/opt/homebrew/bin:/usr/local/bin:$PATH"

echo "==> Building Rust backend and generating UniFFI bindings"
cd "$repo_root"
cargo build --release --workspace
