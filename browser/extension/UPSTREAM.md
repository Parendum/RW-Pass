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

Bundled libraries use the files from these upstream releases:

- [Bootstrap 5.3.2](https://www.npmjs.com/package/bootstrap/v/5.3.2)
  ([source](https://github.com/twbs/bootstrap/tree/v5.3.2)) for the UI.
- [TweetNaCl 1.0.3](https://www.npmjs.com/package/tweetnacl/v/1.0.3) and
  [TweetNaCl utilities 0.15.0](https://www.npmjs.com/package/tweetnacl-util/v/0.15.0)
  ([source](https://github.com/dchest/tweetnacl-js/tree/1.0.3) and
  [utilities source](https://github.com/dchest/tweetnacl-util-js/tree/v0.15.0))
  for the native messaging protocol.
- [WebExtension polyfill 0.12.0](https://www.npmjs.com/package/webextension-polyfill/v/0.12.0)
  ([source](https://github.com/mozilla/webextension-polyfill/tree/0.12.0)).
- [Fork Awesome 1.1.7](https://www.npmjs.com/package/fork-awesome/v/1.1.7)
  ([source](https://github.com/ForkAwesome/Fork-Awesome/tree/1.1.7)) for UI icons.
