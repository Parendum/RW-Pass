<p align="center">
  <img src="assets/rw-pass.svg" alt="RW Pass Vault core logo" width="128" height="128">
</p>

<h1 align="center">RW Pass</h1>

<p align="center">
  <strong>Your vault. Your control.</strong><br>
  A local-first KeePass password manager, powered by Rust and Flutter.
</p>

<p align="center">
  <a href="LICENSE"><img src="https://img.shields.io/badge/License-MIT-007f78" alt="License: MIT"></a>
  <a href="core/"><img src="https://img.shields.io/badge/Core-Rust-000000?logo=rust&amp;logoColor=white" alt="Core: Rust"></a>
  <a href="app/"><img src="https://img.shields.io/badge/UI-Flutter-02569B?logo=flutter&amp;logoColor=white" alt="UI: Flutter"></a>
  <a href="docs/CORE.md"><img src="https://img.shields.io/badge/Format-KDBX_3%2F4-007f78" alt="Format: KDBX 3 and 4"></a>
  <a href="docs/QA.md"><img src="https://img.shields.io/badge/Status-In_development-d99a2b" alt="Status: In development"></a>
</p>

<p align="center">
  <a href="https://rwpass.parendum.com/">Website</a> ·
  <a href="https://rwpass.parendum.com/en/support/">Support</a> ·
  <a href="#features">Features</a> ·
  <a href="#platforms">Platforms</a> ·
  <a href="#installation">Installation</a> ·
  <a href="#first-use">Getting started</a> ·
  <a href="#documentation">Documentation</a> ·
  <a href="#license">License</a>
</p>

---

Keep your passwords in ordinary encrypted **`.kdbx` files**, with an adaptive
**Flutter interface**, a portable **Rust core**, native device unlock and mobile
autofill. Use local files or your own SFTP server, including while offline.
**No account, subscription, telemetry or proprietary vault format.**

## Features

- KDBX 3/4 opening; KDBX 4.1 saving, including password + key file and key-file-only databases.
- Vault creation, groups, entry editing/deletion, search, password generation, hidden passwords, clipboard clearing, inactivity/background locking and encrypted recovery copies.
- Time-based one-time passwords (TOTP), including custom hash/length/period settings and Steam codes, stored in compatible protected KeePass fields.
- Desktop group/sidebar/list/detail interface and mobile list/detail navigation. Desktop close-to-tray, Show/Lock/Quit tray actions, and window restoration for explicit browser unlock requests.
- Portable Rust SFTP with password, private-key-file or built-in SSH-key authentication, explicit SHA256 host-key acceptance, encrypted offline cache, atomic uploads, retained encrypted backups and divergence detection.
- Apple Keychain biometric unlock, Android biometric-bound Keystore unlock, and opt-in Linux fprintd + Secret Service convenience unlock.
- A real iOS credential-provider extension and Android AutofillService. Both require authentication before releasing explicitly published credentials.
- Optional [local MCP integration](docs/MCP.md) for desktop agents. Share folders or entries, exclude sensitive items and approve access once per connection and unlocked vault. Agents can create new shared entries. Direct macOS builds also offer [Auto-Type patterns](docs/MCP.md#auto-type-on-direct-macos-builds) for HTTPS login forms.
- Desktop browser integration with RW Pass Browser for Firefox, Safari on macOS and a [local Chromium build](docs/BROWSER.md#chromium). The official KeePassXC-Browser is also supported. Paired extensions receive matching logins for their own dropdown while the vault is unlocked. Saving/updating and fresh standalone TOTP requests require approval.
- Separate Rust/Flutter projects, platform build scripts, interoperability tests and platform documentation.

> [!IMPORTANT]
> RW Pass is in development and has not undergone an independent security audit.
> The upstream KDBX writer is marked experimental; RW Pass additionally decrypts
> and compares every serialized vault before replacement and refuses unrecognized
> XML extensions. Keep backups when evaluating existing databases.
> See [compatibility and security boundaries](docs/CORE.md).

## Platforms

Shared features live in Rust and Flutter; native integrations follow each
platform's storage and authentication model.

| Platform | Device unlock and integration | Validation status |
|---|---|---|
| **Linux** | Opt-in fprintd + Secret Service, browser integration and system tray | Vault and fingerprint workflows exercised; desktop/compositor behavior needs release checks |
| **macOS** | Keychain + Touch ID, browser integration and system tray | Validate signed Keychain, Touch ID, tray behavior and Intel builds for each release |
| **iOS** | Keychain + Face ID / Touch ID, credential-provider extension | Simulator vault workflow exercised; physical-device biometrics and AutoFill pending |
| **Android** | Biometric-gated Keystore and system AutofillService | Emulator vault and Autofill workflows exercised; physical-device and browser delivery checks pending |
| **Windows** | Opt-in Windows Hello + DPAPI, browser integration and system tray | Implemented; native build and runtime validation pending |

Linux and Windows convenience unlock require explicit consent to their weaker
account-level protection. Platform signing, setup and acceptance requirements are
in [Native integration](docs/NATIVE.md) and the [testing guide](docs/QA.md).

## Installation

See the [development guide](docs/DEVELOPMENT.md) to build RW Pass from source.
The installed version appears at the bottom of **Settings**.

### Linux

Use the version number and location of your Linux x64 archive in the example below.
Extract the whole package to a durable location and register it in your user's
application menu:

```sh
rw_version=1.0.0
rw_install_dir="$HOME/.local/opt/rw-pass/$rw_version"
mkdir -p "$rw_install_dir"
tar -xzf "artifacts/RW-Pass-$rw_version-linux-x64.tar.gz" \
  -C "$rw_install_dir" --strip-components=1
python3 "$rw_install_dir/install-linux-desktop.py"
```

Open **RW Pass** from the application menu. For an upgrade, close RW Pass and
register the new version's directory with the same command.
The optional fingerprint feature additionally needs an active Secret Service,
libfprint/fprintd and an enrolled supported reader. Enable **Allow weaker Linux
fingerprint unlock** in Settings, then select the fingerprint-unlock checkbox
when opening your vault with its password.

Use `launch-rw-pass` in the packaged Linux folder. It prefers native Wayland on a Wayland desktop, avoiding an inherited `GDK_BACKEND=x11` setting that can make the UI too small on scaled displays. For explicit X11 compatibility, launch with `RW_PASS_GDK_BACKEND=x11`. Desktop interface size can be adjusted in **Settings → General → Interface size** and is saved separately from the system display scale.

### macOS and Safari

RW Pass Browser for Safari comes with the signed macOS app. Open RW Pass,
go to **Settings → Browser**, enable **Allow browser integration**, choose
**RW Pass Browser** and click **Open Safari Extensions**. Enable the extension,
allow access to the sites you use and [pair it with RW Pass](docs/BROWSER.md#safari-on-macos).
Updating the app also updates the Safari extension. Firefox has a
[separate installation](docs/BROWSER.md#rw-pass-browser).

For an SFTP server on your home or office network, allow RW Pass local-network access when Apple asks. If previously denied, enable it in the system's Privacy & Security settings before retrying the connection.

## First use

1. Create a vault or open/import an existing `.kdbx` file. On mobile, imports are copied into durable application documents; **Export encrypted vault** exports a usable KDBX copy.
2. Save entries and groups normally. Edits are encrypted and saved automatically. **Save an encrypted copy** provides a separate recovery/export file without overwriting an existing file.
3. For SFTP, open **Settings → Sync**. Enter the endpoint and remote path, probe the host fingerprint, verify it independently, then explicitly trust it. Download a remote vault into a local encrypted cache, or synchronize an open local vault to a new remote path. The toolbar shows a non-interactive **Local vault** status until a remote cache is downloaded or **Save connection & sync** explicitly links the open file. A saved connection never enables sync for a different local file. Connections saved by earlier versions need this explicit link once.
4. Choose an SFTP authentication method: **Password**, **Private key file** (with an optional passphrase), or **RW Pass public/private key**. The built-in option creates an Ed25519 key in this device's private application storage. Click **Copy public key** and add that line to the server account's `~/.ssh/authorized_keys`. RW Pass reuses the key for later connections; only its public half is displayed or copied. Set up each device's public key on the server separately.
5. SSH passwords and supplied-key passphrases stay in memory for the current unlocked session and are cleared at lock. Re-enter them when needed. The built-in private key persists in application storage, protected by the app sandbox or your desktop account's file permissions. Offline reads and edits use the normal local encrypted vault. A conflict preserves both copies and asks you to resolve it; entries are not silently merged.
6. For biometric unlock, opt in while entering the master password. Mobile autofill is a separate opt-in in **Settings → Autofill**: publish the unlocked vault, then select RW Pass as the system autofill provider. The protected snapshot stays available after the app locks; refresh it after edits and clear it when disabling autofill.
7. Follow the [setup instructions for your browser](docs/BROWSER.md). Enable integration in **Settings → Browser** on desktop, choose RW Pass Browser or Both, and unlock. Pair the extension once, then choose matching logins in the browser. Manage saved pairing names under **Connected browsers**.

Changes are saved to the local encrypted file immediately. For its linked SFTP connection, **Sync after unlocking** checks the server after password or fingerprint unlock, and **Sync after saving changes** sends saved edits (including browser changes). Both are enabled by default in **Settings → Sync**. A short delay combines nearby saves; newer remote copies are downloaded when safe, and conflicting copies are kept without overwriting either. Offline or unsuccessful sync leaves the local vault usable and displays a notice with retry and settings actions. There is no periodic polling: retry manually, unlock again, or save another edit to trigger another check. Before replacing an existing server database, RW Pass retains its previous encrypted version as `<remote>.rwpass-backup-<uuid>.kdbx`. **Settings → Sync → Backups to keep** defaults to **10** (set **0** to keep all). Older server backups are removed only after a replacement upload has been verified successfully; changing the setting alone, unchanged checks, downloads and failed/unconfirmed uploads do not trigger cleanup. Cleanup failures keep the upload successful and show a notice. Local recovery backups are unaffected.

SFTP passwords and private-key passphrases remain session-only and are forgotten when the vault locks. Password connections therefore need their password entered again in **Settings → Sync**; the **RW Pass public/private key** option supports automatic checks without re-entering a connection password.

Open **Settings** from the welcome screen or the vault toolbar. On desktop, **General** contains interface size and close-to-tray behavior, **Security** contains locking and device unlock, **Sync** contains SFTP, and **Browser** contains extension connections. On mobile, the sections are **Security**, **Sync**, and **Autofill**, which contains the system credential provider.

## Desktop layout

The desktop vault uses a compact KeePassXC-style layout: a collapsible group tree, a table of entries, and properties below the table. Drag the vertical divider to resize the tree or the horizontal divider to resize the properties panel; both sizes are remembered. Entries retain their saved KeePass icons. Passwords stay concealed until explicitly revealed. The phone layout retains its separate entry detail screen.

Drag a group between tree rows to reorder siblings, or onto another group to move it inside. A line marks an insertion; a highlighted row marks the new parent. Hover over a collapsed group to expand it. The database root stays fixed. Group and context menus offer **Sort A–Z / Sort Z–A**, which sort the selected group’s descendants recursively; with the tree focused, **Ctrl+Down / Ctrl+Up** do the same. Group order is saved in the KDBX file. Drag entry rows onto the center of a group to move them there; entries cannot be dropped between groups. Ctrl/Cmd-click toggles selection and Shift-click selects a range, so several entries can be moved together; Ctrl/Cmd+A selects all visible entries when the table is focused. Moves save automatically and keep the current group or search open.

### Entry columns

Right-click an entry-table heading to show or hide columns, or use **View → Columns…**. Drag headers to reorder them and their edges to resize. **Fit to window**, **Fit to contents** and **Reset to defaults** are available; visibility, order and widths persist across restarts. The clock marks entries with TOTP; double-click it to copy a fresh code (invalid settings open setup). Columns also include attachment indicators/names, creation/modification/expiry dates, entry content size, password strength, saved background-color swatches, masked passwords, group and group path. Dates use local time; size counts entry content, not encrypted file size. Strength uses the existing Rust estimator only while enabled. Existing saved layouts stay intact; reset adopts the new defaults with attachment/TOTP indicators and Modified visible. These are display options: attachment management and editing expiration dates or entry colors are not added.

## Password generator

Open the dice button in the desktop toolbar or **Generate strong password** while editing an entry. The generator follows KeePassXC’s compact layout: a password preview with show/hide, regenerate and copy controls, a strength estimate, and separate **Password** and **Passphrase** tabs.

Use the length slider or type an exact length. **Advanced** exposes individual symbol groups, additional/excluded characters, similar-character filtering, a character-from-every-group rule and a hexadecimal preset. Passphrases use the offline EFF large wordlist with configurable word count, separator and capitalization. Options are remembered between visits; generated passwords are not saved in preferences. In an entry, choose **Use password** to apply the result or **Close** to retain the original field. Copying uses the normal 30-second clipboard clearing.


## One-time passwords

On desktop, select an entry and choose **Entry → Set up TOTP…** (also available in the entry context menu). Paste a Base32 secret or an `otpauth://totp` setup link. Default settings use six digits, SHA-1 and a 30-second period; Custom and Steam options cover other services. **Ctrl/Cmd+T** copies a fresh code, and **Ctrl/Cmd+Shift+T** opens the code display. The properties panel shows the code and its expiry countdown.

On mobile, open an entry and select **Set up one-time code**, or use the entry's actions menu. Tap the code to copy it; the countdown warns when it is nearly expired. The clock button in the entry list also copies a fresh code. Existing configurations can be edited or removed with confirmation.

Secrets stay in the encrypted KDBX file, codes are generated offline in the Rust core, and copying uses the normal clipboard clearing. Existing KeePassXC/KeePassium `otp`, legacy `TOTP Seed`/`TOTP Settings`, and KeePass `TimeOtp-*` configurations are recognized. This implementation supports time-based codes; counter-based HOTP, camera/QR import/export and OTP autofill are not included. Setup accepts a manually entered secret or pasted setup link.

## Documentation

| Guide | What's inside |
|---|---|
| [Development](docs/DEVELOPMENT.md) | Build, update, test and release RW Pass |
| [Architecture](docs/ARCHITECTURE.md) | Rust/Flutter boundary, native channels and data ownership |
| [Core and sync](docs/CORE.md) | KeePass compatibility, cryptography, SFTP safe saves and backup rotation |
| [Native integration](docs/NATIVE.md) | Device unlock, mobile autofill, signing and platform setup |
| [Browser setup](docs/BROWSER.md) | RW Pass and official KeePassXC-Browser installation and permissions |
| [Testing](docs/QA.md) | Automated checks, integration tests and validation limits |
| [Windows](docs/WINDOWS.md) | Hello/DPAPI protection boundary and required acceptance checks |
| [Branding](docs/BRANDING.md) | Logo masters, icon generation and desktop registration |
| [Upstream references](references/README.md) | Source references and implementation notes |

## Contributing

Bug reports, improvements and documentation contributions are welcome. Use
[Issues](https://github.com/Parendum/RW-Pass/issues) for reproducible bugs and feature
requests, and [pull requests](https://github.com/Parendum/RW-Pass/pulls) for changes.
Include the platform, app revision and steps to reproduce using disposable data.

Keep committed content limited to product code, documentation and synthetic test
data. Never attach a real vault, credentials or screenshots of personal entries.
Read [CONTRIBUTING.md](CONTRIBUTING.md) before contributing; private environment
notes belong in the ignored `.local-notes/` directory.

## Acknowledgments

The desktop experience is informed by [KeePassXC](https://github.com/keepassxreboot/keepassxc),
and mobile behavior by [KeePassium](https://github.com/keepassium/keepassium) and
[KeePass2Android](https://github.com/PhilippC/keepass2android). RW Pass's application
and UI implementations are independent; these projects do not endorse RW Pass.
See the [reference notes](references/README.md) for the source behavior studied.

## License

**RW Pass's original code, documentation and artwork are licensed under the
[MIT License](LICENSE)** — copyright © 2026 RW Pass contributors, except where
otherwise noted. Both Rust packages declare `MIT` in their package metadata.

Third-party components retain their own licenses and attribution:

| Component | License and notices |
|---|---|
| Vendored `keepass` library | [MIT](core/vendor/keepass/LICENSE), with [RW Pass patch notes](core/vendor/keepass/RW_PASS_PATCH.md) |
| Vendored `zxcvbn-c` estimator and dictionaries | MIT: [Tony Evans](core/vendor/zxcvbn/LICENSE-Tony-Evans.txt), [Dropbox / Dan Wheeler](core/vendor/zxcvbn/LICENSE-Dropbox.txt); [provenance](core/vendor/zxcvbn/README.md) |
| EFF long passphrase wordlist | CC BY 4.0; [attribution and provenance](core/data/README.md) |
| Public KeePass test fixtures | [MIT upstream notice](core/tests/fixtures/UPSTREAM-LICENSE); [fixture documentation](core/tests/fixtures/README.md) |

Other dependencies retain their respective upstream licenses. The application’s
MIT license does not replace those terms.
