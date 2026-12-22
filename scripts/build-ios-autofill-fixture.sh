#!/bin/bash
# Simulator-only login form, independent of the RW Pass app and its Keychain.
set -euo pipefail
cd "$(dirname "$0")/.."
source_dir=tests/ios-autofill-fixture
app="$PWD/artifacts/ios-autofill-fixture/Receiver.app"
mkdir -p "$app"
cp "$source_dir/Info.plist" "$app/Info.plist"
sdk="$(xcrun --sdk iphonesimulator --show-sdk-path)"
xcrun --sdk iphonesimulator swiftc -parse-as-library -sdk "$sdk" \
  -target "$(uname -m)-apple-ios16.0-simulator" \
  -o "$app/Receiver" "$source_dir/Receiver.swift"
codesign --force --sign - "$app"
printf '%s\n' "$app"
