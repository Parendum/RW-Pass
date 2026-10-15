#!/usr/bin/env bash
set -euo pipefail

APP_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
APP_BINARY="$APP_DIR/rw_pass"
if [[ ! -x "$APP_BINARY" ]]; then
  APP_BINARY="$APP_DIR/../app/build/linux/x64/release/bundle/rw_pass"
fi
if [[ ! -x "$APP_BINARY" ]]; then
  printf 'Build RW Pass first with scripts/build-linux.sh --release.\n' >&2
  exit 1
fi

# Editors can export GDK_BACKEND=x11 even inside a Wayland session. That
# bypasses per-monitor scaling on KDE. Prefer the native display connection;
# retain X11 fallback and a deliberate per-app override for troubleshooting.
if [[ -n "${RW_PASS_GDK_BACKEND:-}" ]]; then
  export GDK_BACKEND="$RW_PASS_GDK_BACKEND"
elif [[ -n "${WAYLAND_DISPLAY:-}" && "${XDG_SESSION_TYPE:-}" != x11 ]]; then
  export GDK_BACKEND=wayland,x11
fi

exec "$APP_BINARY" "$@"
