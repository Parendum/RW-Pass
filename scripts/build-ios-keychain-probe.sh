#!/bin/bash
# Diagnostic only: retains production passcode+current-biometry Keychain ACL.
set -euo pipefail
cd "$(dirname "$0")/.."
out="$PWD/artifacts/ios-keychain-probe"
app="$out/KeychainProbe.app"
mkdir -p "$app"
cat > "$app/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?><!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd"><plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>wang.ruiz.rwpass.keychainqa</string><key>CFBundleExecutable</key><string>KeychainProbe</string><key>CFBundleName</key><string>RW Pass Keychain QA</string><key>CFBundlePackageType</key><string>APPL</string><key>CFBundleVersion</key><string>1</string><key>CFBundleShortVersionString</key><string>1.0</string><key>NSFaceIDUsageDescription</key><string>Test production biometric Keychain access with disposable data.</string><key>RWKeychainAccessGroup</key><string>RWTEST0000.wang.ruiz.rwpass.shared</string><key>UILaunchScreen</key><dict/><key>UIApplicationSceneManifest</key><dict><key>UIApplicationSupportsMultipleScenes</key><false/></dict><key>CFBundleSupportedPlatforms</key><array><string>iPhoneSimulator</string></array><key>MinimumOSVersion</key><string>16.0</string><key>UIDeviceFamily</key><array><integer>1</integer></array>
</dict></plist>
PLIST
cat > "$out/entitlements.plist" <<'PLIST'
<?xml version="1.0"?><plist version="1.0"><dict>
<key>keychain-access-groups</key><array><string>RWTEST0000.wang.ruiz.rwpass.shared</string></array>
</dict></plist>
PLIST
sdk="$(xcrun --sdk iphonesimulator --show-sdk-path)"
xcrun swiftc -sdk "$sdk" -target arm64-apple-ios16.0-simulator -o "$app/KeychainProbe" tests/apple-keychain-simulator/Probe.swift app/ios/Runner/RWKeychain.swift
if [[ "${1:-}" == "--empty-entitlements-control" ]]; then
  # Diagnostic control: expected to launch but deny the protected group (-34018).
  # Does not alter RWKeychain's access group or biometric/passcode ACL.
  printf '%s\n' '<?xml version="1.0"?><plist version="1.0"><dict/></plist>' > "$out/entitlements.plist"
fi
codesign --force --sign - --entitlements "$out/entitlements.plist" "$app"
codesign -d --entitlements :- "$app"
printf '%s\n' "$app"
