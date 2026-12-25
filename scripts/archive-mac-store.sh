#!/bin/bash
# Produce a sandboxed archive. Distribution is a separate step in Organizer.
set -euo pipefail
cd "$(dirname "$0")/.."
number="${1:?Specify the Mac App Store build number}"
[[ "$number" =~ ^[1-9][0-9]*$ ]] || exit 2
version="$(awk '/^version: / {split($2,v,"+"); print v[1]}' app/pubspec.yaml)"
archive="$PWD/artifacts/asc-mac-$version/RW-Pass-$number.xcarchive"
[[ $# == 1 || ( $# == 2 && "${2:-}" == --verify ) ]] || exit 2
if [[ "${2:-}" != --verify ]]; then
  [[ ! -e "$archive" ]] || { echo "Archive already exists: $archive" >&2; exit 1; }
  ./scripts/build-macos.sh --release --config-only --build-number="$number"
  xcodebuild -workspace app/macos/Runner.xcworkspace -scheme Runner \
    -configuration Release -destination 'generic/platform=macOS' \
    -archivePath "$archive" -allowProvisioningUpdates \
    'SWIFT_ACTIVE_COMPILATION_CONDITIONS=$(inherited) RW_PASS_APP_STORE' \
    RW_PASS_RUNNER_ENTITLEMENTS=Runner/AppStore.entitlements \
    ENABLE_HARDENED_RUNTIME=YES ONLY_ACTIVE_ARCH=NO archive
fi
app="$archive/Products/Applications/rw_pass.app"
codesign --verify --deep --strict "$app"
[[ ! -e "$app/Contents/MacOS/rw-pass-mcp" ]] || {
  echo "The standalone MCP helper must be excluded from this archive." >&2
  exit 1
}
universal() {
  local archs
  archs=" $(lipo -archs "$1") "
  [[ "$archs" == *" arm64 "* && "$archs" == *" x86_64 "* ]]
}
universal "$app/Contents/Frameworks/librw_pass_core.dylib"
check() {
  codesign -d --entitlements :- "$1" 2>/dev/null | python3 -c '
import plistlib, sys
entitlements = plistlib.loads(sys.stdin.buffer.read())
print(str(entitlements["com.apple.security." + sys.argv[1]]).lower())
' "$2"
}
for target in "$app" "$app/Contents/PlugIns/SafariWebExtension.appex" "$app/Contents/MacOS/rw-pass-browser-host"; do
  [[ "$(check "$target" app-sandbox)" == true ]]
  binary="$target"
  if [[ -d "$target" ]]; then
    binary="$target/Contents/MacOS/$(plutil -extract CFBundleExecutable raw "$target/Contents/Info.plist")"
  fi
  universal "$binary"
done
[[ "$(check "$app/Contents/MacOS/rw-pass-browser-host" inherit)" == true ]]
[[ "$(check "$app" files.bookmarks.app-scope)" == true ]]
[[ "$(plutil -extract CFBundleVersion raw "$app/Contents/Info.plist")" == "$number" ]]
echo "Verified Mac App Store archive: $archive"
