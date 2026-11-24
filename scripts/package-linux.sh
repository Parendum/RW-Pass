#!/usr/bin/env bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
VERSION="$(awk '$1 == "version:" { split($2, parts, "+"); print parts[1] }' "$ROOT/app/pubspec.yaml")"
if [[ ! "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
    printf 'Expected a release version in app/pubspec.yaml, got %s\n' "$VERSION" >&2
    exit 1
fi
"$ROOT/scripts/build-linux.sh" --release
ARTIFACTS="$ROOT/artifacts"
mkdir -p "$ARTIFACTS"
STAGING="$(mktemp -d "$ARTIFACTS/.linux-package.XXXXXX")"
trap 'rm -r -- "$STAGING"' EXIT
PACKAGE="$STAGING/RW-Pass"
mkdir "$PACKAGE"
cp -a "$ROOT/app/build/linux/x64/release/bundle/." "$PACKAGE/"
install -m 755 "$ROOT/scripts/launch-linux.sh" "$PACKAGE/launch-rw-pass"
install -m 755 "$ROOT/scripts/install-linux-desktop.py" "$PACKAGE/install-linux-desktop.py"
cp "$ROOT/assets/rw-pass.png" "$ROOT/LICENSE" "$PACKAGE/"
printf '%s\n' "$VERSION" > "$PACKAGE/VERSION"
printf 'RW Pass %s — Linux release\n\n' "$VERSION" > "$PACKAGE/README.txt"
cat >> "$PACKAGE/README.txt" <<'TEXT'
Run ./launch-rw-pass from this directory. Keep lib/ and data/ alongside the executable.
Register the application menu and Wayland taskbar icon with:
./install-linux-desktop.py
Keep this directory in place after registration; rerun the installer if you move it.
The launcher prefers native Wayland scaling when available. To force X11:
RW_PASS_GDK_BACKEND=x11 ./launch-rw-pass
Runtime: GTK3, libsecret and normal Flutter desktop libraries.
Optional fingerprint: fprintd/libfprint, enrolled reader and desktop Secret Service.
See the repository docs/QA.md and docs/NATIVE.md for validation/security limitations.
TEXT
ARCHIVE="RW-Pass-$VERSION-linux-x64.tar.gz"
tar -C "$STAGING" -czf "$STAGING/$ARCHIVE" RW-Pass
mv "$STAGING/$ARCHIVE" "$ARTIFACTS/$ARCHIVE"
printf 'Packaged %s\n' "$ARTIFACTS/$ARCHIVE"
