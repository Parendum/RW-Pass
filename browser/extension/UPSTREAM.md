# RW Pass Browser fork

This Firefox extension is based on KeePassXC-Browser, copyright its upstream
contributors and distributed under GNU GPL version 3. See `LICENSE` and the
notices in the source files. The RW Pass modifications to this extension are
also distributed under GPL-3.0.

Upstream: https://github.com/keepassxreboot/keepassxc-browser
Source revision: c0c42f557a27c4b05c3928820659c65987583a04 (1.10.4.1).

Changes: Firefox manifest, extension identity and RW Pass icons, toolbar and
field branding, user-facing translations and help links, plus the native host
name in `background/client.js`. Release checks for the upstream desktop app
were removed. RW Pass implements the compatible protocol;
the supported capabilities and differences are documented in `docs/BROWSER.md`.
This is an unofficial fork and is not endorsed by the KeePassXC project.
