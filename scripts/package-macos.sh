#!/bin/bash
# Keep each phase separate so that packaging never implicitly uploads a build.
set -euo pipefail
cd "$(dirname "$0")/.."
version=$(awk '/^version: / {print $2}' app/pubspec.yaml)
[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+\+[0-9]+$ ]] || exit 2
out="$PWD/artifacts/macos/$version"
archive="$out/RW-Pass.xcarchive"
app="$out/distribution/rw_pass.app"
name="RW-Pass-${version%+*}-macos-universal.dmg"
dmg="$out/$name"
mkdir -p "$out"

fail() { echo "$*" >&2; exit 1; }
plist() { /usr/libexec/PlistBuddy -c "Print :$2" "$1"; }
check_version() {
  local info="$1/Contents/Info.plist"
  [[ "$(plist "$info" CFBundleShortVersionString)+$(plist "$info" CFBundleVersion)" == "$version" ]] ||
    fail "Unexpected version in $1"
}

if [[ "${1:-}" == archive ]]; then
  [[ ! -e "$archive" ]] || fail "An archive already exists for $version"
  [[ -z "$(git status --porcelain)" ]] || fail "Commit the release sources first"
  ./scripts/build-macos.sh --release --config-only
  xcodebuild -workspace app/macos/Runner.xcworkspace -scheme Runner \
    -configuration Release -destination 'generic/platform=macOS' \
    -archivePath "$archive" -allowProvisioningUpdates \
    ENABLE_HARDENED_RUNTIME=YES ONLY_ACTIVE_ARCH=NO archive
  check_version "$archive/Products/Applications/rw_pass.app"
  [[ -z "$(git status --porcelain)" ]] || fail "Build changed the source tree"
  git rev-parse HEAD > "$out/source-commit"
  exit 0
fi

case "${1:-}" in
  package|notarize|validate) ;;
  *) fail "Usage: $0 archive|package|notarize|validate" ;;
esac
team=$(plist "$archive/Info.plist" ApplicationProperties:Team)
[[ "$team" =~ ^[A-Z0-9]{10}$ ]] || fail "Missing archive team"
verify_signature() {
  local details
  details=$(codesign -dv --verbose=4 "$1" 2>&1)
  grep -q '^Authority=Developer ID Application:' <<< "$details" &&
    grep -qx "TeamIdentifier=$team" <<< "$details" &&
    grep -q '^Timestamp=' <<< "$details" || fail "Invalid Developer ID signature on $1"
  if [[ "$1" != "$dmg" ]]; then
    grep -q 'flags=.*runtime' <<< "$details" || fail "Hardened runtime missing on $1"
    lipo -verify_arch arm64 "$1"
    lipo -verify_arch x86_64 "$1"
  fi
}

if [[ "$1" == package ]]; then
  [[ ! -e "$dmg" ]] || fail "Image already exists at $dmg"
  dmgbuild="$PWD/artifacts/macos/installer-tools/bin/dmgbuild"
  [[ -x "$dmgbuild" ]] || fail "Install dmgbuild as described in docs/DEVELOPMENT.md"
  identity=$(security find-identity -v -p codesigning |
    awk -v team="($team)" '/"Developer ID Application:/ && index($0,team) {print $2}')
  [[ "$identity" =~ ^[A-F0-9]{40}$ ]] || fail "Expected one local Developer ID Application identity for the archive team"
  options="$out/export.plist"
  plutil -create xml1 "$options"
  plutil -insert method -string developer-id "$options"
  plutil -insert destination -string export "$options"
  if [[ -n "${RW_PASS_MACOS_PROFILE:-}" ]]; then
    plutil -insert signingStyle -string manual "$options"
    plutil -insert signingCertificate -string "$identity" "$options"
    plutil -insert provisioningProfiles -xml '<dict/>' "$options"
    /usr/libexec/PlistBuddy -c "Add :provisioningProfiles:wang.ruiz.rwpass string $RW_PASS_MACOS_PROFILE" "$options"
  else
    plutil -insert signingStyle -string automatic "$options"
  fi
  plutil -insert teamID -string "$team" "$options"
  plutil -insert manageAppVersionAndBuildNumber -bool false "$options"
  xcodebuild -exportArchive -archivePath "$archive" -exportPath "$out/distribution" \
    -exportOptionsPlist "$options" -allowProvisioningUpdates
  ext="$app/Contents/PlugIns/SafariWebExtension.appex"
  check_version "$app"
  check_version "$ext"
  codesign --verify --deep --strict "$app"
  for binary in "$app"/Contents/MacOS/* "$ext/Contents/MacOS/SafariWebExtension" \
    "$app/Contents/Frameworks/librw_pass_core.dylib"; do
    verify_signature "$binary"
  done
  [[ -x "$app/Contents/MacOS/rw-pass-mcp" ]] || fail "Missing MCP helper"
  swift scripts/dmg-background.swift "$out" "${version%+*}"
  tiffutil -cathidpicheck "$out/background.png" "$out/background@2x.png" -out "$out/background.tiff"
  "$dmgbuild" -s scripts/dmg-settings.py -D app="$app" -D background="$out/background.tiff" "RW Pass" "$dmg"
  codesign --sign "$identity" --timestamp --identifier wang.ruiz.rwpass.dmg "$dmg"
  hdiutil verify "$dmg"
  # Finder metadata added during packaging can invalidate a strict check.
  (
    mount=$(mktemp -d "$out/check.XXXXXX")
    hdiutil attach -readonly -nobrowse -noautoopen -mountpoint "$mount" "$dmg"
    trap 'hdiutil detach "$mount" && rmdir "$mount"' EXIT
    [[ "$(readlink "$mount/Applications")" == /Applications ]] || fail "Invalid Applications link"
    codesign --verify --deep --strict "$mount/RW Pass.app"
  )
fi

codesign --verify --strict "$dmg"
verify_signature "$dmg"
if [[ "$1" == package ]]; then
  echo "Ready for notarization: $dmg"
  exit 0
fi
if [[ "$1" == notarize ]]; then
  if [[ -n "${NOTARY_KEY_PATH:-}" ]]; then
    auth=(--key "$NOTARY_KEY_PATH" --key-id "${NOTARY_KEY_ID:?Missing API key ID}"
          --issuer "${NOTARY_ISSUER:?Missing team issuer ID}")
  else
    auth=(--keychain-profile "${NOTARY_PROFILE:?Set the notarytool Keychain profile name}")
  fi
  receipt="$out/submission.json"
  [[ ! -e "$receipt" ]] || fail "Existing submission. Check its status before resubmitting."
  xcrun notarytool submit "$dmg" "${auth[@]}" --wait --output-format json > "$receipt" ||
    [[ -s "$receipt" ]] || fail "Check notarytool history before retrying."
  id=$(plutil -extract id raw "$receipt")
  xcrun notarytool log "$id" "${auth[@]}" "$out/notary-log.json"
  [[ "$(plutil -extract status raw "$receipt")" == Accepted ]] || fail "Review $out/notary-log.json"
  xcrun stapler staple "$dmg"
fi
xcrun stapler validate "$dmg"
codesign --verify --strict "$dmg"
spctl --assess --type open --context context:primary-signature --verbose=4 "$dmg"
(cd "$out" && shasum -a 256 "$name" | tee "$name.sha256")
