#!/bin/bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
export CARGO_TARGET_DIR="$ROOT/core/target"
# cargo-ndk discovers ANDROID_NDK_HOME or Android SDK's installed NDK.
command -v cargo-ndk >/dev/null || { echo 'Install cargo-ndk: cargo install cargo-ndk' >&2; exit 1; }
cd "$ROOT/core"
cargo ndk -t arm64-v8a -t armeabi-v7a -t x86_64 -o "$ROOT/app/android/app/src/main/jniLibs" build --release
cd "$ROOT/app"
flutter pub get
flutter build apk --target-platform android-arm,android-arm64,android-x64 "$@"
