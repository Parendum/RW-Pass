# Browser integration

In **Settings → Browser**, enable the connection and choose
**RW Pass Browser**, **Legacy autofill**, or **Both**. The choice is saved on this device.
Both enables the two browser protocols against the same unlocked vault; it does
not combine RW Pass with a simultaneously connected KeePassXC desktop database.
Firefox and Chromium-based browsers require a separate native host registration.
Safari uses the extension and helper embedded in the signed macOS app.

## Chromium

RW Pass Browser for Chromium uses the same content scripts, popup and native
protocol as the Firefox build. Its Manifest V3 package has a separate service
worker and a stable development ID derived from the public key in
`browser/chromium/development-key.txt`.

### Chrome Web Store

For the Parendum extension `lgjckoaefalplkebalkheaklbbefgmlo`, run this
once per OS user with Python and Rust/Cargo from the repository or review kit.

```sh
python3 scripts/install-browser-host.py --protocol rw_pass_browser --chromium-target chrome
```

This authorizes just the store ID and replaces any prior Chrome development
registration. The [Parendum release guide](CHROME_WEB_STORE.md) covers the unlisted package,
store ID, bridge registration and migration. Once published, follow the shared
listing link and choose **Add to Chrome**. Install the store bridge for your OS
account, disable the unpacked copy and follow steps 2–4 below in each profile.
Chrome manages store updates. The following unpacked procedure is for development.

### On another computer or operating system account

Install [RW Pass for desktop](DEVELOPMENT.md), Python 3.8+ and Rust with Cargo.
From an up-to-date checkout, run this once as the user who runs Chrome. It
creates the unpacked extension, builds the native host and authorizes both
the development ID and the store ID in Google Chrome.

```sh
python3 scripts/package-chromium.py --install chrome
```

On Windows use `py -3` in place of `python3`. The bridge and the extension
both need to be on the new machine. Keep the unpacked directory in place
and writable only by trusted users. For a build without registration, omit
`--install chrome`.

### In each Chrome profile

Profiles under the same operating system account can reuse the installed
bridge and the same unpacked directory. Repeat the following steps in each
profile, using a distinct connection name such as **Chrome Work**.

1. In `chrome://extensions`, enable **Developer mode**, choose **Load unpacked**
   and select `artifacts/chromium/extension`. Leave that directory in place.
   Chrome may disable unpacked extensions if Developer mode is turned off.
2. Open RW Pass, enable **Settings → Browser → Allow browser integration**,
   select **RW Pass Browser** or **Both** and open the intended vault.
3. Choose **Connect** in the RW Pass Browser popup and approve a distinct name
   in RW Pass. Each vault needs its own pairing. A paired extension can receive
   matching credentials while that vault is open.
4. Reopen the popup. Confirm it shows the connection name. Refresh login
   pages that were open before installation.

### Updates and other browsers

Update the checkout, rerun the install command, click **Reload** on the
extension card in each profile and refresh open login tabs. Verify the ID
matches the one printed by the script. Existing pairings should be retained.

The isolated target option leaves Firefox and the official KeePassXC host
registration alone. Use `chromium`, `edge` or `brave` in place of `chrome` for
their respective per-user locations on macOS and Linux. Windows supports
Chrome, Chromium and Edge. Validate each browser separately. The app must
already be running. The extension supports HTTP and HTTPS pages. It leaves
passkeys to the browser. The backend limitations under RW Pass Browser apply.

See the [Chromium checks](QA.md#chromium-browser-extension) and Chrome's
[unpacked extension instructions](https://developer.chrome.com/docs/extensions/get-started/tutorial/hello-world),
[extension ID documentation](https://developer.chrome.com/docs/extensions/reference/manifest/key)
and [native messaging registration](https://developer.chrome.com/docs/extensions/develop/concepts/native-messaging).

## Safari on macOS

This first Safari build is for local testing. Use a disposable vault and a
single trusted test site until you have checked filling and locking in Safari.

1. Open the signed RW Pass app. For a local checkout, follow the
   [macOS build and signing instructions](DEVELOPMENT.md#macos-and-ios).
2. In RW Pass, open **Settings → Browser**, enable **Allow browser integration**
   and select **RW Pass Browser** or **Both**. Choose **Open Safari Extensions**.
3. In **Safari → Settings → Extensions**, enable **RW Pass Browser**.
   Allow access to your test site and reload its login page. The extension
   needs page access to find forms and match credentials.
4. Unlock the test vault. Click the extension in Safari, choose **Connect**
   and approve a distinct name such as **Safari MacBook** in RW Pass.
   Each browser has its own pairing.
5. Check that the matching test login fills, another domain receives no match,
   and locking RW Pass removes the suggestions. Check saving with dummy data
   and confirm the review prompt in RW Pass before accepting.

Open the updated app to register the new Safari extension. The Firefox XPI and host installer are separate.
If Safari lists an older build, quit Safari and RW Pass and reopen the new
app first. Check that both targets use the same local development team.

The Xcode target packages the shared RW Pass Browser sources with
`scripts/package-safari.py` and the adapters in `browser/safari/`.
Safari calls the sandboxed Swift handler using native messaging. The handler
forwards framed requests over a Unix socket in the shared App Group to the
bundled Rust helper. RW Pass starts the helper while the selected browser
mode allows RW Pass Browser. The extension checks for vault state changes
while connected and keeps submitted forms in memory. HTTP Basic Auth and
passkeys are unavailable in this build. See [Apple's native messaging guide](https://developer.apple.com/documentation/safariservices/messaging-between-the-app-and-javascript-in-a-safari-web-extension).

## RW Pass Browser

The signed Firefox build and the Safari build have separate release checks.
Keep a way to open the vault directly in RW Pass.

`browser/extension` is a Firefox extension based on KeePassXC-Browser. It retains
the upstream browser interface and uses the KeePassXC-compatible protocol,
but has its own extension ID and native host name. It can therefore coexist
with KeePassXC's own extension and native host. In **Settings → Browser**,
enable **RW Pass Browser** or **Both**.

Install the bridge without taking over KeePassXC's registration:

```sh
python3 scripts/install-browser-host.py --protocol rw_pass_browser
```

In Firefox, open `about:addons`, open the gear menu, and choose **Install
Add-on From File**. Select the [Mozilla-signed RW Pass Browser 1.10.4.1 XPI](../browser/releases/rw-pass-browser-1.10.4.1.xpi),
then connect the extension and approve its pairing in RW Pass. This installation
survives Firefox restarts. The package was signed from source commit `154903c`
and has a [SHA-256 checksum](../browser/releases/rw-pass-browser-1.10.4.1.xpi.sha256)
that can be checked with `sha256sum -c` from `browser/releases` on Linux.

For development, use `about:debugging` → **This Firefox** → **Load Temporary
Add-on** and select `browser/extension/manifest.json`.

RW Pass Browser requires desktop Firefox 140 or later, which shows the add-on's
data consent prompt. The extension sends page and form
URLs to the local RW Pass bridge for credential matching. Saving a login
sends the username and password to the same bridge for approval and storage
in the vault.

The extension uses the same RW Pass backend and limitations described below for
the official extension. In particular, matching and site permissions can
differ from KeePassXC, and passkeys, browser password generation, global
auto-type and browser-driven vault creation/locking are not supported by RW
Pass. Keeping the upstream UI does not add those backend capabilities.
The extension's provenance and GPL license are recorded in its directory.

## Official KeePassXC-Browser

1. Install the official signed [Firefox extension](https://addons.mozilla.org/en-US/firefox/addon/keepassxc-browser/),
   or the official extension linked from [KeePassXC's browser page](https://keepassxc.org/docs/KeePassXC_GettingStarted#_browser_integration).
   You do not need to sign or temporarily load this extension.
2. From this repository, run:

   ```sh
   python3 scripts/install-browser-host.py --protocol keepassxc
   ```

   Rust and Python 3 are required by this source-based installer. It builds and
   installs the host for the current user only. RW Pass Browser uses its separate
   `rw_pass_browser` registration described above.
3. Restart the browser, open RW Pass, select **RW Pass Browser** or **Both** in
   Settings, and unlock the intended vault.
4. Click the official extension's **Connect** button. Approve the connection in
   RW Pass and give this browser a unique pairing name. The pairing is saved
   inside the encrypted vault, so subsequent sessions can recognize it.
5. Use the extension's ordinary field icon or toolbar to choose a login in its
   own dropdown. While the vault is unlocked, the paired extension receives all
   eligible matching usernames/passwords and available current OTP codes without
   a separate RW Pass fill chooser. Pairing authorizes these lookups. Saving or
   updating, creating a group, and standalone fresh TOTP requests still require
   approval in RW Pass. Saving previews the website, username, entry title and
   destination group while keeping the password concealed.

The official extension owns its website UI, field detection, credential cache and
settings such as automatic submission. Its own settings control those behaviors;
selecting a login and filling the webpage happen in the browser. RW Pass does
not log credentials. Pair only a browser extension you trust with the matching
credentials from this vault.
For the official extension, RW Pass offers entries for the same registered site
domain, preserving the URL scheme and effective port. Paths, queries and fragments
do not restrict candidates. For example, an entry saved at
`https://account.example.org/security` is offered at
`https://login.example.org/signin`. Matching logins populate the
extension's list, and selecting one fills that account.

KeePassXC itself can request first-time site-access confirmation unless access is
remembered or its **Always allow access** setting is enabled. RW Pass deliberately
uses the paired connection as authorization for matching lookups while unlocked;
it does not implement that separate per-site permission database.

The bundled offline Public Suffix List includes private hosting suffixes, such
as `github.io`, so separately hosted tenants remain separate sites. IP addresses,
localhost, unknown suffixes and public-suffix-only hosts match only their exact
host. Stored URLs without a scheme default to HTTPS. Existing additional URL
fields named `KP2A_URL` or beginning with that prefix also supply candidates;
wildcards and entry-reference expressions are not expanded. Arbitrary custom
fields are not searched, and saved URLs are not rewritten.

This sibling-subdomain policy deliberately goes beyond KeePassXC's default
limited subdomain matching. HTTP/HTTPS differences and different effective ports
still prevent a match. A form with no separately approved submission origin must
submit to the page's exact origin; an existing saved submission-origin pin stays
exact. Domain matching never broadens the form destination. Recycle-bin,
template, expired and browser-hidden entries remain excluded. Only current OTP
codes leave the core; OTP seeds never go to the browser.

### Manage connected browsers

Unlock the intended vault and open **Settings → Browser → Connected browsers**
to see its saved connection names. Choose **Remove** and confirm to save the
revocation in that encrypted vault. The removed connection can no longer authorize
requests, and its name can be reused for a new connection. Reconnect or connect
again from the extension if it retains the old connection. Removing a connection
does not change the browser's native-host registration or another vault's keys.

### Existing KeePassXC installation

The official extension always calls the fixed host name
`org.keepassxc.keepassxc_browser`. A browser profile cannot use that name for two
password-manager applications at once. Switching RW Pass's setting alone does not
change the browser registration.

The installer refuses to overwrite another KeePassXC host registration. To review
and deliberately redirect it to RW Pass:

```sh
python3 scripts/install-browser-host.py --protocol keepassxc --takeover-keepassxc --dry-run
python3 scripts/install-browser-host.py --protocol keepassxc --takeover-keepassxc
```

It records the original per-user registrations before replacement. To restore
those registrations and reconnect the official extension to KeePassXC:

```sh
python3 scripts/install-browser-host.py --restore-keepassxc
```

Restart the browser after changing registrations. Restoration preserves subsequent
changes made by another installer rather than overwriting them. No system-wide
registration is modified. Existing KeePassXC database pairing metadata remains
untouched; RW Pass requests its own explicit pairing.

## Tray and browser unlock

Desktop windows close to the system tray by default. Change this in
**Settings → General → Close window to system tray**. The tray
menu provides **Show RW Pass**, **Lock** and **Quit**. Quit saves and locks the
vault before exiting; a failed save/recovery keeps the app running. The existing
background-lock setting also applies when the window is hidden or minimized.
Without a usable tray host, closing minimizes the window instead of hiding it.

When the vault is locked, clicking KeePassXC-Browser's field icon restores RW Pass
and opens the last vault's unlock dialog. If that vault already has a saved
biometric key, a visible authentication prompt starts immediately; choose
**Use password** to cancel the scan and use the master password instead.
Repeated requests do not stack dialogs or restart scanning. No browser request
bypasses the master password or biometrics.
Background availability checks never open the dialog or request focus. Approval
dialogs for an unlocked vault also bring RW Pass forward.
Window activation remains subject to the desktop compositor's focus policy.

The app must already be running (a tray window counts), and browser integration
must be enabled. Updating the app does not update a previously installed native
host: rerun the installer for the selected protocol to install the new bridge.

## Protocol and security boundaries

The original host `wang.ruiz.rw_pass` continues to accept only an origin-bound
`fill` request. A separate `keepassxc-wrapper` invokes the same portable Rust host
with `--keepassxc`. Official traffic uses NaCl-compatible X25519 /
XSalsa20-Poly1305 encrypted messages, per-client transport keys and strict nonce
validation. Persistent pairing keys are checked against the currently unlocked
KDBX vault on every authenticated action. Changing the vault invalidates pending
requests. Actions that require approval use bounded, single-use tokens bound to
an immutable request. Authenticated `get-logins` returns matching credentials
directly for the official extension's own chooser while the vault is unlocked.
Saving and pairing are acknowledged only after the encrypted vault has been saved.

Supported official actions are `change-public-keys`, `get-databasehash`,
`associate`, `test-associate`, `get-logins`, `set-login`, `get-totp`,
`get-database-groups` and `create-new-group`. Protocol version **2.6.6** is a
compatibility level, not the RW Pass application version. Passkeys, browser
password generation, global auto-type, browser-driven vault creation/locking and
other unsupported actions return an error. This is not a claim of complete
KeePassXC feature parity. Only one unlocked RW Pass vault is served at a time.

On Linux/macOS, the app and host communicate over a private per-user Unix socket
inside a mode-0700 directory. On Windows, the connection uses loopback only and a
fresh 256-bit bearer token in a current-user-only ACL-protected descriptor.
Locking, disabling integration or changing the selected protocol cancels pending
requests. A restricted listener remains available while locked so explicit unlock
requests can restore the window; credential operations still return locked errors.
The official host polls availability while idle and sends lock/unlock
notifications so the extension clears its credential cache across vault and mode
changes. Status probes receive prompt, nonce-correlated busy responses while approval is pending, so the extension does not time out behind the dialog. The request queue is bounded. A busy vault does not masquerade as a disconnected native host. Native
manifests restrict which extensions can start each host.
Processes already running as the same OS user are outside this isolation boundary.

The installer covers per-user Firefox, Chrome/Chromium, Edge and Brave locations
on Linux/macOS and the existing Windows registry locations. Windows ACL, registry
and installed-browser runtime behavior still require validation on Windows.

## Validation

After a signed macOS release build, use Node.js 18 or newer, Swift and Flutter
to test the packaged background scripts, Swift socket client, bundled helper,
approval flow, matching and lock handling against a disposable KDBX file.

```sh
cd app
export RW_PASS_SAFARI_APP="$PWD/build/macos/Build/Products/Release/rw_pass.app"
export RW_PASS_CORE_LIBRARY="$RW_PASS_SAFARI_APP/Contents/Frameworks/librw_pass_core.dylib"
flutter test --no-pub test/safari_browser_native_test.dart
```

The test substitutes the Safari APIs and extension request context. Check
site permissions, the popup, real form filling and the app sandbox manually
using the [Safari steps](#safari-on-macos).

`integration/keepassxc_firefox_installed.py` is the disposable signed-Firefox
integration driver. It installs the actual Mozilla-signed extension into a fresh
profile, uses its ordinary runtime/content-script actions and routes them through
the real native host, Flutter app and Rust vault. Its scenario checks two
matching logins with real, trusted keyboard selection in the official dropdown,
plus pairing, mutation and fresh TOTP approvals. This wrapper is Linux-only;
running it on macOS is refused because native-host registration isolation has
not been established there. Run this scenario for each release; protocol and widget tests do not replace installed-browser acceptance.
It never changes a personal profile, vault or native-host registration.
Protocol tests use the upstream
extension's independent TweetNaCl implementation as an interoperability peer.
See [QA.md](QA.md) for testing instructions and platform limits.

References: [KeePassXC-Browser protocol](https://github.com/keepassxreboot/keepassxc-browser/blob/develop/keepassxc-protocol.md),
[Chrome native messaging](https://developer.chrome.com/docs/extensions/develop/concepts/native-messaging),
[Firefox native messaging](https://developer.mozilla.org/en-US/docs/Mozilla/Add-ons/WebExtensions/Native_messaging).
