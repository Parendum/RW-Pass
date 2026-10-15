#!/usr/bin/env python3
"""Register this RW Pass bundle in the current user's application menu."""

import argparse
import os
from pathlib import Path
import shutil
import subprocess
import tempfile


APPLICATION_ID = "wang.ruiz.rw_pass"


def desktop_argument(value: str) -> str:
    """Escape a literal executable path for the desktop entry Exec field."""
    value = value.replace("%", "%%")
    for character in ('\\', '"', '`', '$'):
        value = value.replace(character, '\\' + character)
    # Desktop string-value parsing consumes one layer before Exec parsing.
    return '"' + value.replace('\\', '\\\\') + '"'


def atomic_write(destination: Path, content: bytes) -> None:
    destination.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.NamedTemporaryFile(dir=destination.parent, delete=False) as output:
        temporary = Path(output.name)
        try:
            output.write(content)
            output.flush()
            temporary.chmod(0o644)
            temporary.replace(destination)
        finally:
            temporary.unlink(missing_ok=True)


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--bundle", type=Path, help="Directory containing rw_pass and launch-rw-pass.")
    args = parser.parse_args()
    script_dir = Path(__file__).resolve().parent
    if args.bundle is not None:
        bundle = args.bundle.expanduser().resolve()
        launcher = bundle / "launch-rw-pass"
    elif (script_dir / "rw_pass").is_file():
        bundle = script_dir
        launcher = bundle / "launch-rw-pass"
    else:
        bundle = script_dir.parent / "app/build/linux/x64/release/bundle"
        launcher = script_dir / "launch-linux.sh"
    if not (bundle / "rw_pass").is_file() or not os.access(launcher, os.X_OK):
        parser.error("Build RW Pass first, or select an extracted package with --bundle.")

    template = bundle / "data" / f"{APPLICATION_ID}.desktop"
    icons = bundle / "data/icons"
    if not template.is_file():
        template = script_dir.parent / "app/linux" / f"{APPLICATION_ID}.desktop"
    if not (icons / "rw-pass.png").is_file():
        icons = script_dir.parent / "assets"
    png = icons / "rw-pass.png"
    symbolic = icons / "rw-pass-symbolic.svg"
    if not all(path.is_file() for path in (template, png, symbolic)):
        parser.error("The bundle is missing native desktop icon resources; rebuild or extract it again.")
    if any(character in str(launcher) for character in ("\n", "\r", "\0")):
        parser.error("The bundle path cannot contain a newline or NUL character.")

    data_dir = Path(os.environ.get("XDG_DATA_HOME") or Path.home() / ".local/share").expanduser()
    if not data_dir.is_absolute():
        parser.error("XDG_DATA_HOME must be an absolute path.")
    desktop_file = data_dir / "applications" / f"{APPLICATION_ID}.desktop"
    content = "\n".join(
        # GLib checks the first executable before expanding %% field escapes.
        # env keeps a literal percent in the bundle path in an argument instead.
        "Exec=/usr/bin/env " + desktop_argument(str(launcher)) if line.startswith("Exec=") else line
        for line in template.read_text(encoding="utf-8").splitlines()
    ) + "\n"
    atomic_write(data_dir / "icons/hicolor/256x256/apps" / f"{APPLICATION_ID}.png", png.read_bytes())
    atomic_write(data_dir / "icons/hicolor/scalable/apps" / f"{APPLICATION_ID}-symbolic.svg", symbolic.read_bytes())
    atomic_write(desktop_file, content.encode("utf-8"))
    for program, arguments in (
        ("update-desktop-database", [str(desktop_file.parent)]),
        ("gtk-update-icon-cache", ["--force", "--ignore-theme-index", str(data_dir / "icons/hicolor")]),
    ):
        if shutil.which(program):
            subprocess.run([program, *arguments], check=False, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    print(f"Registered RW Pass: {desktop_file}")
    print("The application menu and Wayland taskbar use the RW Pass icon when the app is reopened.")


if __name__ == "__main__":
    main()
