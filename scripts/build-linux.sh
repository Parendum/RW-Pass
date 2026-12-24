#!/bin/bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
export CARGO_TARGET_DIR="$ROOT/core/target"
cargo build --manifest-path "$ROOT/core/Cargo.toml" --release
cargo build --manifest-path "$ROOT/mcp/Cargo.toml" --locked --release --target-dir "$ROOT/mcp/target"
cd "$ROOT/app"
flutter pub get
flutter build linux "$@"
