# Testing and validation

This guide describes repeatable checks and current validation boundaries. Keep
machine-specific results, private server details and troubleshooting notes in the
ignored `.local-notes/` directory; generated logs and screenshots belong in
`artifacts/`. Test with disposable vaults and isolated application/browser profiles.
See [CONTRIBUTING.md](../CONTRIBUTING.md) for repository content guidelines.

## Automated checks

From the repository root:

```sh
cargo test --manifest-path core/Cargo.toml
cargo clippy --manifest-path core/Cargo.toml --all-targets -- -D warnings
cargo test --manifest-path browser/host/Cargo.toml
```

From `app/`:

```sh
flutter analyze
flutter test
```

Tests that exercise the native Rust bridge need a built library. Build with the
platform script in `scripts/`, or set `RW_PASS_CORE_LIBRARY` to its location where
supported by the test. Do not substitute a stale installed library when validating
core changes.

Coverage includes:

- KDBX preservation, public upstream fixtures, wrong-key rejection, encrypted
  persistence, external-edit conflicts and non-overwriting recovery.
- Group ordering, entry moves, saved icons, metadata columns, password generation,
  strength estimation and TOTP standards/interoperability.
- SFTP authentication and pinning, interrupted writes, atomic replacement,
  published-file verification, concurrent remote edits and backup rotation. The
  real loopback SSH fault tests in `core/src/sync_tests.rs` verify that failed
  publication never deletes older backups and cleanup errors preserve a successful
  synchronization result with a warning.
- Flutter settings, responsive layouts, column preferences, drag-and-drop,
  automatic synchronization, retention settings, clipboard ownership and lock races.
- Biometric saved-key visibility, preparation/cancellation, stale callbacks and
  password fallback; desktop tray lifecycle and browser-requested unlock.
- Browser framing, encrypted official-extension protocol, authenticated login
  retrieval, site/submission-origin checks, approval-bound writes, save/pair
  durability, connection revocation and lock-state rejection.

## Independent integration checks

Build the Rust release library first. The following scripts accept its path:

```sh
python3 integration/core_interop.py /path/to/librw_pass_core.so
python3 integration/sftp_managed_key.py /path/to/librw_pass_core.so
```

The first requires `keepassxc-cli` and checks bidirectional KDBX compatibility,
Unicode, history, moves and external-edit recovery through the C ABI. The second
requires OpenSSH tools and starts a disposable loopback-only server to check
managed/external keys, pinning, encrypted upload/download and backup retention.
`integration/sftp_smoke.py` documents the arguments for a separately prepared
disposable OpenSSH fixture.

Additional drivers under `integration/` cover generator strength, OTP
interoperability, browser DOM behavior, installed browser flows and the Linux
release launcher. Read each driver's prerequisites before running it. Use isolated
profiles and disposable data; never register a public test key on a real server.

From `app/`, exercise the real Flutter → Rust flow on a supported target:

```sh
flutter test integration_test/vault_flow_test.dart -d linux
flutter test integration_test/native_platform_test.dart -d linux
```

Replace the device selector for other platforms. The vault flow creates an entry,
verifies encrypted persistence, locks, rejects a wrong password and reopens. Run
native integration entrypoints separately to avoid shared generated-output and
runner collisions. Native availability/denial tests do not prove successful
hardware authentication.

## Visual and desktop acceptance

Screenshot tests are opt-in. On Linux, install Noto Sans and DejaVu Sans Mono at
the system paths used by the screenshot fixtures, then run from `app/`:

```sh
UPDATE_SCREENSHOTS=true flutter test test/settings_screenshots_test.dart
```

Other `*_screenshots_test.dart` files cover the vault, generator, OTP, columns,
biometric dialogs, browser approvals and managed SFTP keys. Material icons resolve
from the active Flutter SDK. Output goes to `artifacts/screenshots/`; inspect
images for clipping, small-window layout, desktop scaling and mobile keyboard
constraints. Never capture a personal vault for committed test evidence.

For Linux tray acceptance, run `python3 integration/linux_tray_launcher.py` against
a release bundle, following its documented prerequisites. Also check the normal
launcher, title-bar close, tray restore/quit, loss of the tray host and a browser
request to reopen a locked vault. A GTK-only fixture cannot detect Flutter's
window-close handler ordering. Compositor focus policies can affect foreground
activation and must be exercised in runtime acceptance.

## macOS development acceptance

Configure your own development signing as described in [NATIVE.md](NATIVE.md).
From the repository root, build the current Rust core and Flutter app together:

```sh
./scripts/build-macos.sh --debug
codesign --verify --deep --strict app/build/macos/Build/Products/Debug/rw_pass.app
```

For Safari, build the signed release and run the [packaged integration test](BROWSER.md#validation).
It substitutes the browser APIs. Check the [Safari workflow](BROWSER.md#safari-on-macos)
in the browser as well, including a rebuild after changing a bundled script.

Run native integration entrypoints separately from `app/`:

```sh
flutter test integration_test/vault_flow_test.dart -d macos
flutter test integration_test/native_platform_test.dart -d macos
flutter test integration_test/macos_keychain_signing_test.dart -d macos --dart-define=RW_PASS_TEST_PROTECTED_KEYCHAIN=true
```

The opt-in Keychain test requires a signed app and available enrolled biometrics.
It creates, checks and deletes only uniquely named disposable items, including an
empty secret. It does not read a protected secret, perform a Touch ID scan or
establish successful biometric unlock. Exercise successful authentication,
rejection, cancellation and saved-key cleanup separately on enrolled hardware.

The noninteractive presence-query regression uses the production Swift source
with injected lookup results and never contacts the system Keychain:

```sh
mkdir -p artifacts
xcrun swiftc app/macos/Runner/RWKeychain.swift tests/apple-keychain-presence/PresenceTests.swift -framework Security -framework LocalAuthentication -o artifacts/apple-keychain-presence-tests
artifacts/apple-keychain-presence-tests
```

For welcome-layout acceptance, check Settings and Quit without scrolling at
800×600, 738×600 and 650×460, plus 125% interface scaling and a saved vault. Check
that the form still scrolls to biometric actions and errors, wide desktop layouts
remain usable at limited height, and mobile layouts retain Settings without Quit.
The automated cases are in `app/test/welcome_layout_test.dart`.

For lifecycle acceptance, keep an unlocked disposable vault covered by another
window and verify the browser connection remains available. Then separately
exercise application Hide, minimize, close-to-tray, display/system sleep and
session switching with background locking enabled and disabled. Explicit Lock
must always lock. The additional `com.apple.screenIsLocked` notification is an
undocumented best-effort signal; actual OS Lock Screen delivery needs a separate
manual check. Ordinary occlusion must not stand in for that check.

## Official browser connection and chooser acceptance

The relevant automated checks are `core/src/browser_tests.rs`,
`core/tests/browser_protocol.rs`, `core/tests/browser_connections.rs`, native-host
wire tests, and Flutter's `official_browser_test.dart`,
`browser_connections_test.dart` and `desktop_lifecycle_test.dart`.

Use synthetic entries to check:

- A paired official extension receives eligible matching logins directly while
  unlocked, with both accounts available to its own chooser and no app fill dialog.
  Results are sorted and capped; unrelated fields and OTP seeds are excluded.
- Registered-domain matching preserves scheme/effective port, private suffix
  tenant boundaries, exact submission pins, and excluded/expired entry rules.
  Scheme-less saved URLs and literal `KP2A_URL*` fields are covered.
- Locked, dirty, forged and revoked connections return no credentials; delayed
  replies cannot survive a vault/session or browser-mode change.
- Connection names load only from the unlocked vault. Confirmation is required to
  remove one; encrypted save/reopen preserves revocation and makes its name reusable.
  Stale lists and dialogs cannot affect another vault; save failure stays visible.
- Pairing, login/group writes and standalone fresh TOTP still require approval.

For installed-browser acceptance, follow
`integration/keepassxc_firefox_installed.py` and its prerequisites. The wrapper
supports Linux only and refuses macOS because isolated native-host registration
has not been established there. The scenario uses a fresh profile, the signed
extension (or the temporary local extension with `--rw-pass`) and disposable vaults; it selects two logins through the extension's
actual dropdown using trusted keyboard input. Updating the scenario or passing
protocol/widget tests does not verify its live execution on a new revision.
Native-host Unix-socket fixtures need a short temporary-directory path; set
`TMPDIR` accordingly if the OS socket-path limit is exceeded.

## Platform validation boundaries

Earlier acceptance covers Linux and macOS arm64 vault workflows, iOS simulator
vault workflows and Android emulator vault/Autofill workflows. These results do
not imply that every later change has been rebuilt or validated on every target.
Record the exact revision and checks for each release in sanitized release notes.

| Platform | Required acceptance and remaining limitations |
|---|---|
| Linux | Exercise supported enrolled hardware with fprintd and Secret Service, consent, rejection, cancellation and key cleanup. Test Wayland/X11 scaling and tray behavior. Fingerprint unlock is explicitly weaker account-level protection. |
| macOS | Validate signed Keychain access on compatible enrolled hardware. Exercise successful Touch ID, cancellation, tray runtime and Intel builds for each release. Direct-distribution builds require signing/notarization before release. |
| iOS | Simulator builds verify compilation, extension embedding and FFI; physical-device biometric and shared-Keychain AutoFill success remain unverified. Both targets need matching provisioning. |
| Android | Enrolled emulator acceptance does not validate physical hardware or browser website delivery. Both require device acceptance. Replace debug signing before distribution. |
| Windows | Native compilation, Hello/DPAPI, ACLs, tray behavior, installer and installed browser flows remain unvalidated. Follow the matrix in [WINDOWS.md](WINDOWS.md). |

See [NATIVE.md](NATIVE.md) for opt-in Linux fingerprint tests, the disposable Android
Autofill fixture, Apple Keychain diagnostics and LAN permission checks. Hardware
tests must verify success as well as rejection, cancellation, cleanup and remaining
locked after failures. No authentication or storage bypass is an acceptable test
substitute.

## Release checks

Build through `scripts/build-*.sh` or `scripts/build-windows.ps1` so the current
Rust core is packaged with Flutter. Confirm native-library loading, platform
signing, extension/provider registration and lifecycle behavior on each target.
Keep generated archives and their checksums under ignored `artifacts/`; do not
commit binaries containing developer paths, signing material or runtime data.
Public product assets and documented public test fixtures are intentional source
assets, not release archives.
