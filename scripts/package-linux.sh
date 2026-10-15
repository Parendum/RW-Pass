#!/usr/bin/env bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
"$ROOT/scripts/build-linux.sh" --release
mkdir -p "$ROOT/artifacts/linux/RW-Pass"
cp -a "$ROOT/app/build/linux/x64/release/bundle/." "$ROOT/artifacts/linux/RW-Pass/"
install -m 755 "$ROOT/scripts/launch-linux.sh" "$ROOT/artifacts/linux/RW-Pass/launch-rw-pass"
install -m 755 "$ROOT/scripts/install-linux-desktop.py" "$ROOT/artifacts/linux/RW-Pass/install-linux-desktop.py"
cp "$ROOT/assets/rw-pass.png" "$ROOT/artifacts/linux/RW-Pass/"
cp "$ROOT/LICENSE" "$ROOT/artifacts/linux/RW-Pass/"
cat > "$ROOT/artifacts/linux/RW-Pass/README.txt" <<'TEXT'
RW Pass — Linux development build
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
tar -C "$ROOT/artifacts/linux" -czf "$ROOT/artifacts/RW-Pass-linux-x64.tar.gz" RW-Pass
printf 'Packaged %s\n' "$ROOT/artifacts/RW-Pass-linux-x64.tar.gz"
