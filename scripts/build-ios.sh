#!/bin/bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT/app"
# file_picker 10's Swift package unconditionally enables the media picker.
# Use the document-only configuration in ios/Podfile for iOS builds.
export FLUTTER_SWIFT_PACKAGE_MANAGER=false
flutter pub get
flutter build ios "$@"

# A global Flutter setting can override the environment flag above.
picker_config="ios/Pods/Target Support Files/file_picker/file_picker.release.xcconfig"
if ! grep -q 'PICKER_DOCUMENT=1' "$picker_config" ||
   grep -Eq 'PICKER_(MEDIA|AUDIO)=' "$picker_config" ||
   grep -q 'DKImagePickerController' ios/Podfile.lock; then
  echo "Expected a document-only iOS picker. Check the Swift Package Manager setting in docs/DEVELOPMENT.md." >&2
  exit 1
fi
