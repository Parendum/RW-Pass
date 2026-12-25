# Testing and validation

This guide describes repeatable checks and current validation boundaries. Keep
machine-specific results, private server details and troubleshooting notes in the
ignored `.local-notes/` directory; generated logs and screenshots belong in
`artifacts/`. Test with disposable vaults and isolated application/browser profiles.
See [CONTRIBUTING.md](../CONTRIBUTING.md) for repository content guidelines.

## Local MCP

Use the [setup guide](MCP.md) and a disposable vault. On macOS, build the
direct app and run the test against its actual helper and library.

```sh
cargo test --locked --manifest-path core/Cargo.toml --lib mcp::
cargo clippy --locked --manifest-path mcp/Cargo.toml -- -D warnings
./scripts/build-macos.sh --release
bundle="$PWD/app/build/macos/Build/Products/Release/rw_pass.app/Contents"
codesign --verify --deep --strict "$bundle/.."
(cd app && RW_PASS_MCP="$bundle/MacOS/rw-pass-mcp" \
  RW_PASS_CORE_LIBRARY="$bundle/Frameworks/librw_pass_core.dylib" \
  flutter test --no-pub test/mcp_native_test.dart test/mcp_settings_test.dart test/mcp_auto_type_test.dart)
mkdir -p artifacts/autotype
swiftc app/macos/Runner/AutoType.swift integration/auto_type/main.swift -o artifacts/autotype/guards
artifacts/autotype/guards
```

The native test redirects the helper and socket to a temporary directory.
It uses two independent agents with the same name, denial, revocation,
a delayed approval, locking, reopening and encrypted creation. On Windows and
Linux substitute the corresponding packaged executable and core library.

Before shipping, confirm the direct build contains the helper and the Mac App
Store archive omits it. Check the visible permission prompt on each target.
Right-click a parent folder and exclude it. Share one child folder and
explicitly enable a sibling entry in **Edit entry**. Exclude an entry inside
the shared child. Confirm the icons, sorting and inheritance after reopening,
then reset each override. Use a disposable TOTP for the credential check.
Verify the agent sees only the intended entries, gets the current code without
the seed, and cannot choose a private destination. Check newly created items
in the app after locking and reopening. Confirm replacing the vault from SFTP
ends approvals. Exercise the Windows descriptor ACL and both tokens on Windows.

### Auto-Type manual checks on macOS

The native MCP test exercises the helper and KDBX with a simulated keyboard
channel. The Swift harness checks real event encoding without posting events.
For a live check, use a disposable HTTPS form and follow the
[Auto-Type setup](MCP.md#auto-type-on-direct-macos-builds). Never use a
personal vault in these tests.

- Try without Accessibility, on a different origin, in the address bar,
  and in a plain text field for a password. Expect no credential input.
- Check the default on a two-field page, a double Tab sequence with an
  intermediate checkbox, and `totp` on a separate page. Test punctuation,
  non-ASCII text and a password containing literal braces. Verify the form
  does not receive an Enter event and the clipboard is unchanged.
- Switch windows or lock during a sequence and check that typing stops.
  Check **Type only** denies both read tools before and after reopening.
  Try the integrated browser separately. Record whether it exposes OS
  focus, a secure password control and the web origin.

## Chromium browser extension

Build and [load the unpacked extension](BROWSER.md#chromium). Verify the installer
and generated files from the repository root. To exercise a desktop build on macOS,
use a disposable profile and a fresh vault path.

```sh
python3 -B -m unittest discover -s browser/host/tests
node integration/chromium/worker.cjs
node integration/chromium/popup.cjs
python3 integration/chromium/fixture.py \
  app/build/macos/Build/Products/Release/rw_pass.app/Contents/Frameworks/librw_pass_core.dylib
```

The Node check exercises synchronous worker startup, cold messages, disconnect,
alarm recovery and bounded retries with a simulated port. To additionally test
pairing, saving, matching, reconnecting and locking with the actual native
host and KDBX engine, run this in another terminal from the repository root.
This test uses a separate temporary HOME and a simulated browser API.

```sh
export RW_PASS_CHROMIUM_DIR="$PWD/artifacts/chromium/extension"
export RW_PASS_CORE_LIBRARY="$PWD/app/build/macos/Build/Products/Release/rw_pass.app/Contents/Frameworks/librw_pass_core.dylib"
(cd app && flutter test --no-pub test/chromium_browser_native_test.dart)
```

The Python fixture creates `artifacts/chromium/Chrome-QA.kdbx` with the public test
password `Chromium-Test-Only-42`. Use `--vault` with a new filename for repeat
runs. Never add real secrets to this file. Keep the fixture process running
for the test, then stop it with Ctrl+C. The loopback page blocks form submission.

1. Open that test vault in RW Pass. In Chrome, visit `http://127.0.0.1:48657/`,
   choose **Connect** in the popup and approve only the named test vault.
2. Select the synthetic login. Verify **PASS - test login filled**. Click the
   TOTP icon and approve the request for the local test origin. Verify
   **PASS - six digits**. This checks field filling, not the mathematical value.
3. Use `http://localhost:48657/` as a negative control. No entry should match.
4. Reload the extension and the first page. Fill via the in-field icon without
   pairing again. Lock RW Pass. The popup should report the locked state and
   stop offering matches. Already filled web fields belong to the page.
5. Choose **Reopen database** from Chrome. Verify the native dialog appears,
   cancel once, then unlock and check that suggestions resume.
6. Confirm the Chrome development host allows exactly the unpacked ID and
   the Parendum store ID, Firefox still has its own registration, and the
   Safari resources and signed XPI are unchanged.

## Chrome Web Store package

Follow [Parendum's release procedure](CHROME_WEB_STORE.md). The release script
exports committed files only. To test a working tree before committing, use
`python3 scripts/package-chromium.py --store` instead. For each candidate,
extract the upload into a fresh directory, separate from the development
build. On macOS or Linux run the following from the repository root.

```sh
python3 -B -m unittest discover -s browser/host/tests
./scripts/prepare-chrome-store.sh
version=$(python3 -c 'import json; print(json.load(open("browser/extension/manifest.json"))["version"])')
out="$PWD/artifacts/chrome-store"
archive="rw-pass-browser-$version.zip"
(cd "$out" && shasum -a 256 -c "$archive.sha256")
candidate=$(mktemp -d "$out/check.XXXXXX")
python3 -m zipfile -e "$out/$archive" "$candidate"
node integration/chromium/worker.cjs "$candidate"
node integration/chromium/popup.cjs "$candidate"
```

For the native test above set `RW_PASS_CHROMIUM_DIR="$candidate"` instead of
the development path. Build the release host with
`cargo build --release --locked --manifest-path browser/host/Cargo.toml` first.
The test uses the real local host and core with a simulated Chrome API.

For listing screenshots and a separate real Chromium UI check, use a test-only
Playwright install outside the upload. These commands start fresh profiles,
intercept the synthetic site locally and substitute two sample matches in the
test worker. The extension's actual content scripts display and fill them.
The test aborts if the profile has a live bridge.

```sh
tools="$PWD/artifacts/cws-tools"
npm install --prefix "$tools" --ignore-scripts --no-audit --no-fund playwright@1.56.1
export PLAYWRIGHT_BROWSERS_PATH="$tools/browsers"
"$tools/node_modules/.bin/playwright" install chromium --no-shell
NODE_PATH="$tools/node_modules" node integration/chromium/store.cjs "$candidate"
```

Inspect all four 1280 × 800 PNGs in `artifacts/chrome-store/` before uploading.
Verify that the field icon, open account selector and filled form are visible
and contain only test data. Follow the [review instructions](../browser/chromium/store/review.md)
on a clean machine with the real store ID before submission. Verify the store
registration contains just that ID and repeat after installation from the
unlisted link. Check that copying version info works on a click and that the
optional password-saving setting prompts for permission.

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
for platform in macos ios; do
  xcrun swiftc "app/$platform/Runner/RWKeychain.swift" tests/apple-keychain-presence/PresenceTests.swift -framework Security -framework LocalAuthentication -o "artifacts/$platform-keychain-presence-tests" || exit 1
  "artifacts/$platform-keychain-presence-tests" || exit 1
done
```

On an enrolled iPad, open a disposable vault with its password and select
**Enable Touch ID unlock**. Lock RW Pass and relaunch it. Check that
**Unlock with Touch ID** is visible without an authentication prompt at launch.
Choose it, cancel the scan and switch to the password form. The form should
offer Touch ID again without offering to overwrite the existing key. Retry
with a matching finger and confirm the same vault opens.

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

## iOS Password AutoFill in Simulator

Use a **new disposable iPhone simulator**. This opt-in test replaces the
provider snapshot and identity list. The receiving UIKit app has no shared
Keychain entitlement, network requests or access to the KDBX. It checks both
fields against public test constants locally.

Configure the [local development team](NATIVE.md#apple-development-signing).
Set `DEVICE` to the booted simulator UDID from `xcrun simctl list devices`.
From the repository root, run the vault workflow before installing the app.

```sh
(cd app && flutter test integration_test/vault_flow_test.dart -d "$DEVICE")
./scripts/build-ios.sh --simulator --debug
./scripts/build-ios-autofill-fixture.sh
xcrun simctl install "$DEVICE" artifacts/ios-autofill-fixture/Receiver.app
xcrun simctl install "$DEVICE" app/build/ios/iphonesimulator/Runner.app
xcrun simctl launch "$DEVICE" wang.ruiz.rwpass
```

In Device Hub select that simulator and enroll simulated Face ID. From RW Pass
use **Settings → Autofill → Open system autofill settings** and enable RW Pass
in iOS. Keep the provider installed between runs with `--no-uninstall`.

Test the vault separately. The test creates a temporary KDBX, stores its
unlock key and locks it. In **Device → Face ID**, reject the first request
and cancel the retry. Check that the test reaches the second prompt, then
authorize it. The test verifies that the vault stayed locked after cancellation,
reopened the same file after success and deleted the test key during cleanup.

```sh
(cd app && flutter test --no-uninstall integration_test/ios_autofill_test.dart \
  -d "$DEVICE" --dart-define=RW_IOS_AUTOFILL_QA=biometric)
```

Publish a disposable credential through the production controller.

```sh
(cd app && flutter test --no-uninstall integration_test/ios_autofill_test.dart \
  -d "$DEVICE" --dart-define=RW_IOS_AUTOFILL_QA=publish)
xcrun simctl launch "$DEVICE" wang.ruiz.rwpass.testreceiver
```

Confirm publication succeeded and the vault locked. In **AutoFill QA**, focus
**Username**, choose **Passwords** and select RW Pass. Test each response in
Device Hub under **Device → Face ID** using the disposable simulator.

1. Before authentication, verify that no usernames or entries appear. Choose
   **Unauthorized with Face ID**. Cancel any retry and verify both fields stay empty.
2. Repeat with **Authorized with Face ID**. Cancel the credential picker
   without selecting a row. Check that the receiver is still empty.
3. Start another request. Require a fresh biometric prompt, authorize it and
   select **AutoFill QA**. Only a **PASS** label verifies both fields matched.
   Clear the fields and repeat to check subsequent requests in the same process.

Publication alone does not establish delivery. Check real biometrics, website
matching and device provisioning separately on a physical iPhone.

Clear the fixture snapshot, then restore the normal app build. Keep the
simulator isolated from personal credentials.

```sh
(cd app && flutter test --no-uninstall integration_test/ios_autofill_test.dart \
  -d "$DEVICE" --dart-define=RW_IOS_AUTOFILL_QA=clear)
./scripts/build-ios.sh --simulator --debug
xcrun simctl install "$DEVICE" app/build/ios/iphonesimulator/Runner.app
xcrun simctl launch "$DEVICE" wang.ruiz.rwpass
```

After clearing, relaunch **AutoFill QA** with empty fields. Choose RW Pass
again and approve Face ID if prompted. Expect **No vault is available for
AutoFill** with publishing instructions. Check that the sheet stays open
until dismissed and neither field receives a value.

## Password AutoFill on iPhone and iPad

Use the [local development team](NATIVE.md#apple-development-signing) and
the device UDID from Xcode as `DEVICE`. Use a disposable KDBX and a synthetic
login for a test form. Publishing replaces the current AutoFill snapshot.

1. Open `app/ios/Runner.xcworkspace`, select the physical device and build
   once to let Xcode obtain profiles for both targets. If the command line
   reports **No Accounts**, check the team in **Xcode → Settings → Apple
   Accounts** and retry from the workspace.
2. Build the normal release entry point with development signing. Check both
   embedded profiles for the selected device and verify that the signed
   entitlements include AutoFill and the same Keychain access group.

```sh
./scripts/build-ios.sh --release --config-only --no-codesign
OUT="$PWD/artifacts/ios-device"
xcodebuild -workspace app/ios/Runner.xcworkspace -scheme Runner \
  -configuration Release -destination "id=$DEVICE" -derivedDataPath "$OUT" build
APP="$OUT/Build/Products/Release-iphoneos/Runner.app"
codesign --verify --deep --strict "$APP"
xcrun devicectl device install app --device "$DEVICE" "$APP"
xcrun devicectl device process launch --device "$DEVICE" wang.ruiz.rwpass
```

3. Import the test vault through Files and enable Touch ID or Face ID at
   unlock. Lock it, cancel the biometric prompt and confirm it stays locked.
   Unlock **Last opened vault** with a new biometric attempt.
4. On the first unlock with biometrics available, look for **Use this vault
   for AutoFill?**. If prompted, use **Open Settings** to enable RW Pass in
   iOS, then return to the vault. Only **Enable AutoFill** should publish.
   On a second test vault, choose **Not now** and check that reopening it
   skips the offer and leaves the previous selection unchanged. Manual setup
   remains available under **Settings → Autofill → Publish this vault to
   system autofill**. After an in-place app update, verify that the same
   local KDBX reopens with its saved key and remembers the choice. Lock RW Pass.
5. In Safari open the exact host saved in the test entry. Check that cancelling
   returns no credential and that approving biometrics and selecting the entry
   fills both fields. Leave the form unsubmitted. Repeat in a native login form.
6. With the test vault still published, try a different website with no
   matching host. Expect a message identifying the requested host. Verify
   the sheet stays open, with no login available to select.
7. Disable publishing for the test vault, remove its saved unlock key in
   **Settings → Security** and verify the test entry is no longer offered.

## Platform validation boundaries

Earlier acceptance covers Linux and macOS arm64 vault workflows, iOS simulator
vault workflows and Android emulator vault/Autofill workflows. These results do
not imply that every later change has been rebuilt or validated on every target.
Record the exact revision and checks for each release in sanitized release notes.

| Platform | Required acceptance and remaining limitations |
|---|---|
| Linux | Exercise supported enrolled hardware with fprintd and Secret Service, consent, rejection, cancellation and key cleanup. Test Wayland/X11 scaling and tray behavior. Fingerprint unlock is explicitly weaker account-level protection. |
| macOS | Validate signed Keychain access on compatible enrolled hardware. Exercise successful Touch ID, cancellation, tray runtime and Intel builds for each release. Direct-distribution builds require signing/notarization before release. |
| iOS | Exercise vault unlock and native Password AutoFill on the simulator using the steps above. Confirm biometric enforcement, shared Keychain access and website matching separately on hardware with matching provisioning for both targets. |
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
