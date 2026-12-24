#!/bin/bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
export PATH="$HOME/.cargo/bin:$PATH"
export CARGO_TARGET_DIR="$ROOT/core/target"
case "${1:-}" in
macos)
  libraries=()
  hosts=()
  mcp_hosts=()
  for architecture in ${ARCHS:-$(uname -m)}; do
    case "$architecture" in arm64) target=aarch64-apple-darwin;; x86_64) target=x86_64-apple-darwin;; *) echo "Unsupported architecture: $architecture" >&2; exit 2;; esac
    rustup target add "$target"
    cargo build --manifest-path "$ROOT/core/Cargo.toml" --release --target "$target"
    libraries+=("$CARGO_TARGET_DIR/$target/release/librw_pass_core.dylib")
    if [ -n "${TARGET_BUILD_DIR:-}" ]; then
      cargo build --manifest-path "$ROOT/browser/host/Cargo.toml" --locked --release \
        --target-dir "$ROOT/browser/host/target" --target "$target" --bin rw-pass-browser-host
      if [[ "${CODE_SIGN_ENTITLEMENTS:-}" != Runner/AppStore.entitlements ]]; then
        cargo build --manifest-path "$ROOT/mcp/Cargo.toml" --locked --release \
          --target-dir "$ROOT/mcp/target" --target "$target"
        mcp_hosts+=("$ROOT/mcp/target/$target/release/rw-pass-mcp")
      fi
      hosts+=("$ROOT/browser/host/target/$target/release/rw-pass-browser-host")
    fi
  done
  mkdir -p "$CARGO_TARGET_DIR/release"
  lipo -create "${libraries[@]}" -output "$CARGO_TARGET_DIR/release/librw_pass_core.dylib"
  if [ -n "${TARGET_BUILD_DIR:-}" ]; then
    helper="$TARGET_BUILD_DIR/$EXECUTABLE_FOLDER_PATH/rw-pass-browser-host"
    mkdir -p "$(dirname "$helper")"
    lipo -create "${hosts[@]}" -output "$helper"
    if [ "${CODE_SIGNING_ALLOWED:-NO}" = YES ]; then
      if [[ "${CODE_SIGN_ENTITLEMENTS:-}" == Runner/AppStore.entitlements ]]; then
        codesign --force --options runtime --sign "${EXPANDED_CODE_SIGN_IDENTITY:--}" \
          --entitlements "$ROOT/app/macos/Runner/BrowserHost.entitlements" "$helper"
      else
        codesign --force --options runtime --sign "${EXPANDED_CODE_SIGN_IDENTITY:--}" "$helper"
      fi
    fi
    mcp="$TARGET_BUILD_DIR/$EXECUTABLE_FOLDER_PATH/rw-pass-mcp"
    if [[ "${CODE_SIGN_ENTITLEMENTS:-}" == Runner/AppStore.entitlements ]]; then
      # Don't leave a helper from a direct build in a reused products folder.
      if [[ -f "$mcp" ]]; then unlink "$mcp"; fi
    else
      lipo -create "${mcp_hosts[@]}" -output "$mcp"
      if [ "${CODE_SIGNING_ALLOWED:-NO}" = YES ]; then
        codesign --force --options runtime --sign "${EXPANDED_CODE_SIGN_IDENTITY:--}" "$mcp"
      fi
    fi
    destination="$TARGET_BUILD_DIR/$FRAMEWORKS_FOLDER_PATH"
    mkdir -p "$destination"
    cp "$CARGO_TARGET_DIR/release/librw_pass_core.dylib" "$destination/"
    install_name_tool -id '@rpath/librw_pass_core.dylib' "$destination/librw_pass_core.dylib"
    if [ "${CODE_SIGNING_ALLOWED:-NO}" = YES ]; then codesign --force --options runtime --sign "${EXPANDED_CODE_SIGN_IDENTITY:--}" "$destination/librw_pass_core.dylib"; fi
  fi
  ;;
ios)
  if [[ "${PLATFORM_NAME:-iphoneos}" == iphonesimulator ]]; then
    if [[ "${ARCHS:-arm64}" == x86_64 ]]; then target=x86_64-apple-ios; else target=aarch64-apple-ios-sim; fi
  else target=aarch64-apple-ios; fi
  rustup target add "$target"
  export IPHONEOS_DEPLOYMENT_TARGET=15.0
  cargo build --manifest-path "$ROOT/core/Cargo.toml" --release --target "$target"
  destination="${BUILT_PRODUCTS_DIR:-$ROOT/app/ios/Rust/$target}/rw-pass-rust"
  mkdir -p "$destination"
  cp "$CARGO_TARGET_DIR/$target/release/librw_pass_core.a" "$destination/librw_pass_core.a"
  ;;
*) echo 'Usage: build-rust-apple.sh macos|ios' >&2; exit 2;;
esac
