# RW Pass identity

The selected **Vault core** direction is a teal vault door with a mint keyhole,
a circular inner rim and two right-hand hinges. Use this mark consistently for
application identity; entry/group icons still come from the user's KeePass file.

`assets/rw-pass.svg` is the editable full-color master. Its gradient and shallow
relief preserve the selected concept while remaining vector artwork.
`assets/rw-pass-symbolic.svg` is the simplified tray/template master, with fewer
edges for small sizes. Linux uses the simplified mint mark on a teal badge to
remain visible on light and dark panels. The Flutter header and welcome illustration share
`app/assets/branding/vault-core.png`.

Run `python3 scripts/generate-icons.py` from any directory to regenerate the
Flutter asset, Linux PNG and embedded tray pixels, macOS application and template
tray assets, iOS app icons, Android launcher icons and Windows ICO. Requires Pillow and `rsvg-convert` from librsvg. iOS gets an opaque
square image so the operating system applies its own mask. macOS tray assets use
template rendering so the system supplies the appropriate foreground color.
Run `python3 scripts/generate-browser-icons.py` to update the Firefox extension's
icons and toolbar states from the same masters.

Linux requires the desktop filename, icon name and Wayland application ID to
match: `wang.ruiz.rw_pass`. After building, run
`python3 scripts/install-linux-desktop.py` to register the repository launcher for
the current user, or run `./install-linux-desktop.py` inside the extracted Linux
package. This adds the application menu entry and theme icons without root.
Quit RW Pass from its tray menu and reopen it to load updated application assets.

The original RW Pass logo artwork and generated icon assets are covered by the
repository's [MIT License](../LICENSE).
