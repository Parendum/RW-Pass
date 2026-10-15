# Upstream source references

Reference directories are independent Git checkouts, ignored by the RW Pass repository. Their source and assets retain their upstream licenses. The MIT-licensed zxcvbn estimator is now separately vendored as documented below; the reference checkouts themselves are not bundled into the app. KeePass2Android is the Android interface and SFTP reference.

| Directory | Upstream | Reference commit |
|---|---|---|
| `keepassxc/` | [keepassxc](https://github.com/keepassxreboot/keepassxc) | `9e0f57a4a4c6c629fa6d0a593acb7d089b1d95cd` |
| `keepassium/` | [keepassium](https://github.com/keepassium/keepassium) | `e651df4f89b0b8550371566ca9aa55a964d2904e` |
| `keepass2android/` | [keepass2android](https://github.com/PhilippC/keepass2android) | `7f850cb63bed9b1a781c93ab49a953fd961d2833` |

To recreate the local checkouts from the repository root:

```sh
mkdir -p references
git clone --depth 1 https://github.com/keepassxreboot/keepassxc.git references/keepassxc
git clone --depth 1 https://github.com/keepassium/keepassium.git references/keepassium
git clone --depth 1 https://github.com/PhilippC/keepass2android.git references/keepass2android
```

## KeePassXC group ordering behavior

The RW Pass implementation was written in Rust and Flutter after inspecting these source locations; it does not import KeePassXC code:

- `keepassxc/src/gui/group/GroupModel.cpp`: `flags()` protects the root from dragging; `dropMimeData()` distinguishes insertion between siblings from dropping inside a group, rejects self/descendant destinations, and adjusts forward moves for removal from the old position.
- `keepassxc/src/core/Group.cpp`: `setParent()` preserves group identity and subtree, appends on an unspecified index, ignores same-position moves, tracks parent changes and updates location time. `sortChildrenRecursively()` sorts descendants case-insensitively and treats the configured recycle bin specially. RW Pass consistently puts the recycle bin last in either direction.
- `keepassxc/src/gui/group/GroupView.cpp`: the tree shows drop indicators and uses move by default; Ctrl+Down sorts A–Z and Ctrl+Up sorts Z–A while the tree has focus.
- `keepassxc/src/gui/MainWindow.ui` and `MainWindow.cpp`: Sort A–Z / Z–A actions are available for groups with children.

RW Pass implements within-vault group moves and recursive sorting, preserving the saved KDBX child order. Copy-drag and cross-database drag-and-drop are outside this change. Insertion uses the destination child list before removing the source, avoiding off-by-one changes when dragging downwards. The database root cannot be moved; the synthetic “All entries” filter is not a drop target.

KeePassium and KeePass2Android provide references for mobile interface, autofill and sync behavior.

## KeePass2Android SFTP authentication

Inspected `keepass2android/src/keepass2android-app/FileSelectHelper.cs`, its `Resources/values/strings.xml` authentication choices, and `src/java/JavaFileStorage/app/src/main/java/keepass2android/javafilestorage/SftpPublicPrivateKeyUtils.java` / `SftpStorage.java`. KeePass2Android separates password, app-owned public/private key and custom private key; it creates an app key only when needed, retains it in private application files and exposes the public key for server setup.

RW Pass independently implements this mechanism in Rust with a persistent Ed25519 key (the reference generates RSA-4096), plus Flutter authentication choices and a public-key copy button. The private half stays in application storage and is never returned through the UI bridge. Existing-key errors do not silently replace a key that a server may already authorize. Passwords and supplied-key passphrases remain session-only. No upstream source or assets are copied.

## KeePassXC entry drag-and-drop behavior

- `keepassxc/src/gui/entry/EntryView.cpp`: extended row selection, move as the default action, and a drag preview containing at most four entry titles/icons plus a remaining count.
- `keepassxc/src/gui/entry/EntryModel.cpp`: `mimeData()` exports deduplicated database/entry UUIDs rather than credential fields.
- `keepassxc/src/gui/group/GroupView.cpp`: `dragMoveEvent()` rejects entry drops above or below group rows.
- `keepassxc/src/gui/group/GroupModel.cpp`: the entry branch of `dropMimeData()` accepts only on-group drops (`row == -1`) and calls `Entry::setGroup()`.
- `keepassxc/src/core/Entry.cpp`: `setGroup()` ignores a same-group move; otherwise it appends to the destination and updates previous-parent/location metadata without editing credential fields or adding an edit-history revision.

RW Pass implements same-vault moves, including multiple selected entries. Batch validation completes before any entry moves. Entries already in the destination are left untouched, while other entries append in drag payload order. Entry drag data contains IDs and session identity; the preview uses titles and saved icons only. Cross-database drags and modifier-key copy-drag are not implemented.

## KeePassXC password generator behavior

The generator follows these inspected source files:

- `keepassxc/src/gui/PasswordGeneratorWidget.ui` and `.cpp`: output/visibility/regenerate/copy controls, quality bar and labels, Password/Passphrase tabs, synchronized sliders and numeric fields, basic/advanced character choices, custom and excluded characters, hexadecimal preset, separator and word case. Basic mode combines all six symbol categories and temporarily ignores advanced-only rules. Entry editing offers an explicit apply action; the standalone generator closes without modifying an entry.
- `keepassxc/src/core/PasswordGenerator.cpp`: character categories, excluded look-alikes, filtering, required categories and randomized output order.
- `keepassxc/src/core/PassphraseGenerator.cpp`: default seven-word EFF large passphrases, lower/upper/title/mixed case (one randomly chosen uppercase word for mixed case), custom separator and word-list entropy estimate.
- `keepassxc/src/core/PasswordHealth.cpp`: the Bad/Poor/Weak/Good/Excellent bands, with thresholds at 0, 40, 75 and 100 bits.

RW Pass independently implements generation in Rust and the responsive interface in Flutter. Generator preferences contain configuration only, never generated output. Passphrases use the bundled EFF large wordlist; importing custom wordlists is outside this change. The hexadecimal preset clears custom characters and look-alike exclusion so it actually offers all sixteen hexadecimal digits. Strength numbers are estimates, not guarantees; see CORE.md for the calculation and data attribution.

### Strength estimator parity correction

The Rust `zxcvbn` 3.1.1 crate saturates its internal guess count at `u64::MAX`, so converting `guesses_log10` to bits plateaus at 64. It also implements a different estimator than KeePassXC's embedded C variant. RW Pass now statically builds the same separately MIT-licensed `zxcvbn.c`, `zxcvbn.h` and generated dictionary from the pinned KeePassXC checkout, with a bounded Rust wrapper. See `core/vendor/zxcvbn/README.md` for provenance and notices. Password generation itself remains in Rust.

`integration/generator_strength.py` compares the public Rust result with a separately compiled oracle from the reference checkout across 16–1,024 generated characters. `app/test/generator_native_test.dart` carries real generator requests/results through the Rust bridge into Flutter, and is enabled with `RW_PASS_CORE_LIBRARY`. These checks use only disposable generated values. They complement fixed-pattern, Unicode/boundary and finite-result core regressions.

## One-time passwords

The TOTP feature is independently implemented in Rust and Flutter after inspecting:

- KeePassXC `src/core/Totp.cpp`, `Entry.cpp`, `src/gui/TotpSetupDialog.{cpp,ui}`, `TotpDialog.cpp`, `DatabaseWidget.cpp` and `MainWindow.ui`: compatible protected fields, default/custom/Steam setup, six-to-ten-digit output, expiry display, fresh-code copying, single-entry actions, and Ctrl+T / Ctrl+Shift+T shortcuts.
- KeePassium `KeePassiumLib/KeePassiumLib/db/totp/TOTPGeneratorFactory.swift`, `TOTPGenerator.swift`, `db/Entry+totp.swift`, `util/OTPCodeFormatter.swift`, `KeePassium/views/OTPButton.swift`, and the entry-field editor/view coordinators: URI and legacy formats, grouped codes, tap-to-copy, one-second updates and warnings during the last ten seconds.
- KeePass2Android's TimeOtp field adapters for the additional UTF-8, hex and Base64 secret representations.

RW Pass keeps seeds out of ordinary entry snapshots, generates codes in the core, and writes a protected canonical `otp` URI when settings are explicitly changed. Unrelated entry fields and HOTP fields are preserved. Reference UI behaviors are adapted to the existing desktop menus/properties and mobile detail screen; QR scanning/export, HOTP generation and OTP autofill are outside this implementation. No GPL reference source or assets are copied into RW Pass.

## Desktop entry columns

Inspected KeePassXC `src/gui/entry/EntryView.cpp` (`showHeaderMenu`, `toggleColumnVisibility`, `resetFixedColumns`, `resetViewToDefaults`), `EntryModel.cpp` (TOTP sort/decorations) and `DatabaseWidget.cpp` (TOTP double-click activation). RW Pass independently implements a checked header context menu, movable/resizable headers, fixed-width OTP indicator, at-least-one-visible-column guard and reset/fit actions. Visibility, full order including hidden columns and explicit widths are stored as application preferences, never in vault entries. Its additional Columns dialog offers drag handles and keyboard-accessible move buttons. The available columns cover currently exposed entry fields: TOTP, title, username, masked password, URL, notes, group and group path. TOTP is first by default, and double-click copies a fresh code or opens setup for an invalid/missing configuration. No upstream source or assets were copied.

## Additional entry metadata columns

The remaining header options were compared with KeePassXC `EntryModel::data/headerData` and `Entry::size`, plus header fit operations in `EntryView`. RW Pass now projects metadata already retained by its KeePass library: attached filenames/indicator, timestamps and expiration flag, entry-content byte size and the saved background-color swatch. Size sums current UTF-8 field/custom-data/tag/auto-type-association content and attachments, excluding history and encrypted-file overhead. Dates display locally but sort by their UTC instants; sizes sort numerically. Password strength reuses the vendored estimator on demand through an unlocked entry-ID operation, never as part of a normal snapshot. Empty/excluded/unsupported values are not presented as weak. The compact menu uses checked semantics and 26-logical-pixel rows instead of Material checkbox-list minimum heights. Fit to contents measures displayed text (including masked passwords), bounds pathological widths and keeps icon columns fixed. Background color is a swatch, not a new color editor or a change to row backgrounds. Existing saved layouts are preserved.

## Official KeePassXC-Browser compatibility

The additional local `keepassxc-browser/` shallow reference is from
[keepassxreboot/keepassxc-browser](https://github.com/keepassxreboot/keepassxc-browser),
commit `c0c42f557a27c4b05c3928820659c65987583a04`. Recreate it with:

```sh
git clone --depth 1 https://github.com/keepassxreboot/keepassxc-browser.git references/keepassxc-browser
```

The implementation was independently written after inspecting its
`keepassxc-protocol.md`, `background/client.js`, `background/keepass.js`,
`background/event.js`, content filling/TOTP handlers and Firefox manifest, plus
KeePassXC `BrowserAction.cpp`, `BrowserMessageBuilder.cpp`, `BrowserService.cpp`
and `NativeMessageInstaller.cpp`. The upstream reference checkout is ignored and
is not bundled. Its TweetNaCl implementation is used only as an independent test
peer. Production cryptography uses the Rust `crypto_box` SalsaBox implementation.

RW Pass supports vault pairing/testing, database identity, authenticated login lookup,
approved login creation/update, current TOTP retrieval and the group chooser/new
group actions used by saving. Wire compatibility is advertised as protocol level
2.6.6 to enable modern TOTP requests without advertising unsupported passkeys or
the extension's password-generator integration. Pairings live in RW Pass's own
encrypted KDBX custom metadata namespace; existing KeePassXC pairings are preserved
but do not silently authorize a new RW Pass connection.

### Website matching behavior

The website-matching comparison uses KeePassXC commit
`b5523be1a1b1b412eb04b34c7bf515eca1ebe08c` and KeePassXC-Browser commit
`c0c42f557a27c4b05c3928820659c65987583a04`. Relevant locations are `BrowserService::handleURL`,
`shouldIncludeEntry`, `sortPriority`, `Config.cpp`, `Entry::getAdditionalUrls`,
`EntryAttributes::AdditionalUrlAttribute`, and `src/gui/UrlTools.cpp` in the
KeePassXC checkout, plus the extension's content URL/form-action handling.

Upstream normally requires scheme matching and matches a stored host against
itself or a child host after checking their public-suffix-aware base domains.
Paths affect ranking rather than ordinary candidate inclusion; best-match-only
is off by default. Scheme-less stored URLs infer HTTPS. Additional URL fields use
the `KP2A_URL` prefix. This does not universally match sibling subdomains such as
`account.example.org` and `login.example.org`.

RW Pass's official protocol offers same-registered-domain sibling candidates
for a paired extension while unlocked, with identical scheme/effective port and
unchanged exact form-submission checks. The separately licensed Rust `psl`
2.1.241 crate embeds the offline ICANN and PRIVATE suffix rules; no network lookup
is performed for matching. IPs and unregistrable/unknown domains require exact
hosts, and separate hosted tenants remain isolated. Literal additional URLs are
supported; wildcard/reference expansion and the upstream ranking system are
outside this change. No GPL source or assets were copied into RW Pass.

### Official login dropdown behavior

The extension's `background/keepass.js::retrieveCredentials` authenticates the
association and sends `get-logins`. `content/keepassxc-browser.js` stores the
returned entries, then `prepareCredentials`/`initLoginPopup` builds both popup
and inline username lists. `content/fill.js::fillFromCombination` shows the
inline chooser when multiple credentials exist and autocomplete is enabled.
`content/autocomplete.js` and `credential-autocomplete.js` select the account
through trusted pointer/keyboard events and fill it by UUID. The Linux integration scenario uses the signed extension's own list and trusted
Marionette arrow/Enter input to select two disposable accounts. It does not
synthesize a chooser or bypass the extension's selection handler. Installed-
browser acceptance is separate from protocol and widget checks; see [QA.md](../docs/QA.md).

KeePassXC `BrowserService::findEntries` distinguishes allowed, denied and unknown
site access, prompting for unknown access unless `alwaysAllowAccess` applies.
RW Pass's chosen policy instead authorizes eligible matching lookups through the
explicit paired browser connection while the vault is unlocked. It returns the
matching passwords and current OTP values to that extension for its own chooser;
pairing, saving/updating, group creation and standalone fresh TOTP remain approved
actions. The RW Pass companion's exact-origin fill approval is unchanged.
