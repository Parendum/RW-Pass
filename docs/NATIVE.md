# Native platform integration

Unlock and autofill implementations use `wang.ruiz.rw_pass/platform` and the methods in ARCHITECTURE.md. Rust owns encrypted vault I/O; these platform handlers manage protected unlock secrets and explicitly published AutoFill snapshots. A failed/cancelled biometric attempt never returns a secret. No platform writes plaintext credential exports.

| Platform | Unlock secret | Native AutoFill | Minimum |
|---|---|---|---|
| Linux | fprintd verification, then Secret Service; explicit weaker-protection consent | Browser companion, not OS provider | GTK3, libsecret, fprintd |
| macOS | Data Protection Keychain, biometryCurrentSet access control | Browser companion; no native provider target | macOS 12 |
| iOS | Keychain, biometryCurrentSet and passcode-set device-only accessibility | Embedded CredentialProvider.appex target | iOS 15 |
| Android | AES-GCM ciphertext + per-use biometric-gated Android Keystore key | RWAutofillService + authenticated selection activity | Android 9/API28 |
| Windows | Windows Hello, then current-user DPAPI; explicit weaker-protection consent | Browser companion; no OS provider | Windows 11/build 22000 for Hello |

The unlock button is shown only for a selected vault with a saved-key availability signal and an available, permitted authentication method. Presence is refreshed on vault changes, app resume, lock, storage and deletion. Native presence checks request metadata only: Secret Service item attributes, Apple Keychain attributes with interaction disabled, Android ciphertext/alias existence, or Windows encrypted-file attributes. An unavailable presence check does not erase previously confirmed state for the same vault; results for an old selection are ignored.

## Desktop window and tray

The separate `rw_pass/desktop` channel exposes `configure({closeToTray})`,
`show`, and `quit`. Native tray actions send `lock` and `quit` requests back to
Flutter; only a subsequent Dart `quit` method call exits the process. Dart saves
and locks through the existing controller first and refuses exit after failed
recovery. Calls have cancellable deadlines, and disposal ends pending operations.

Linux implements StatusNotifierItem and DBusMenu over session D-Bus, with a GTK
XEmbed fallback. Only a confirmed tray host permits hiding; otherwise the window
minimizes. Watcher loss or failed availability checks restore a hidden window;
outdated replies cannot reverse a newer availability result. macOS uses an
NSStatusItem and handles Dock reopening and Cmd-Q. Windows uses Shell_NotifyIcon
and restores the icon or window after Explorer restarts. Restoring removes the
minimized state and requests foreground activation; the OS/compositor controls
whether that request may take focus.

On macOS, automatic background locking follows explicit native events: application hide, window minimize, closing to the menu bar, user-session deactivation, display sleep and system sleep. It also listens for `com.apple.screenIsLocked` through the public distributed-notification API as a best-effort screen-lock signal; that system notification name is undocumented and real screen-lock delivery has not been verified. The `backgroundLock` preference gates these events; the menu bar's **Lock** action always locks. Flutter's macOS `hidden` lifecycle state also includes a window fully covered by another app, so it is not used for this policy. Ordinary focus changes, window occlusion and biometric prompts do not lock the vault. Other platforms retain their existing Flutter background lifecycle handling.

Behavior was checked against KeePassXC `MainWindow::closeEvent`, `hideWindow`,
`bringToFront`, and `BrowserService::openDatabase` in `references/keepassxc`.
Browser activation does not authenticate or decrypt a vault; see [BROWSER.md](BROWSER.md).

## Linux

Install GTK3/libsecret development libraries to compile. Runtime requires the desktop's Secret Service (e.g. GNOME Keyring/KWallet), libfprint, fprintd and an enrolled fingerprint. Reader support depends on the device and installed libfprint version. This integration talks to fprintd directly over system D-Bus: GetDefaultDevice, ListEnrolledFingers, Claim, VerifyStart, VerifyStatus, VerifyStop, Release. Verification has a 30-second timeout, checks for the exact `verify-match` terminal signal and serializes authentication attempts. Native work runs in background GTasks.

Both storing and reading require `allowWeak: true` and a successful fingerprint verification. Without consent the channel rejects the operation. Secret Service handles encrypted-at-rest secret storage and desktop keyring prompts. Linux is **weaker protection**: fprintd is a software authorization gate; the fingerprint does not cryptographically release a hardware-bound encryption key, and another process with the user's unlocked Secret Service access may read the item. There is no plaintext fallback.

A missing key is rejected before activating the reader. Verification errors distinguish a non-matching finger, timeout, unavailable reader, busy reader and other failures. Only a terminal `verify-match` authorizes secret access; retry signals never do. The presence lookup uses `SECRET_SEARCH_NONE`, including locked items without unlocking or loading their secrets.

On Linux, checking **Enable fingerprint unlock** immediately opens a modal and starts a scan, before Unlock is pressed. Successful verification creates an opaque, one-use native authorization for that vault, valid for 120 seconds. The checkbox then shows confirmation. Unlock first validates the password/key file with Rust, consumes the authorization to save the key without another scan, and only then exposes the unlocked vault. Cancelling, unchecking, locking, closing the dialog, or consuming the confirmation revokes it. Wrong passwords never reach key storage. Invalid or expired confirmations fail without silently starting another scan. Other platforms retain their existing system-authentication flow until they advertise preparation support.

Linux native calls have cancellable deadlines: 45 seconds for authentication/storage and 5 seconds for metadata. Locking cancels pending unlock-key storage/retrieval; an abandoned call cannot keep the Flutter busy state active or overwrite the status of a newer operation. The UI identifies fingerprint setup explicitly and provides cancellation. A cancelled write is checked before dispatch and cleaned up with a unique operation label on a best-effort basis; D-Bus cannot guarantee rollback of a write already received by the keyring. Metadata probes are separately bounded so keyring trouble cannot prevent password unlock. The [libsecret synchronous storage API](https://gnome.pages.gitlab.gnome.org/libsecret/func.password_store_sync.html) can wait indefinitely without cancellation, so a fingerprint-only timeout is insufficient.

Build: `scripts/build-linux.sh --release`. It compiles Rust first and packages `librw_pass_core.so` under the Flutter bundle's `lib/`. Direct `flutter build linux` expects the Rust release library to exist.

## Apple

The iOS app and credential provider share a Keychain access group. Both use `kSecAttrAccessibleWhenPasscodeSetThisDeviceOnly` and `.biometryCurrentSet`. Before retrieving a saved vault key or the AutoFill snapshot, RW Pass explicitly requests biometrics with a fresh `LAContext`, zero Touch ID reuse duration and no passcode fallback. The same context accompanies the protected Keychain query. An iOS 26 simulator returned protected data without a prompt when relying on the Keychain query alone. Always [test rejection and cancellation](QA.md#ios-password-autofill-in-simulator) alongside successful reads. Verify enrollment changes and hardware enforcement on a physical iPhone.

In the macOS and iOS apps, a noninteractive metadata query may return `errSecInteractionNotAllowed` for a protected item, including attribute-only and persistent-reference queries. This status is treated only as a protected/unavailable candidate for the unlock UI. A locked Data Protection Keychain can return the same status for a missing item, so it is not proof of exact presence or successful authentication. `errSecItemNotFound` still means absent; missing-entitlement, authentication-failure and cancellation errors remain errors. The probe never retrieves a secret or changes an item. Unlock still requires the existing biometric-protected read and Rust vault password validation; a failed probe/read never deletes or rewrites the saved key. Exercise physical Touch ID scanning and the complete unlock flow separately on enrolled hardware. See [Apple's explanation of Data Protection Keychain errors](https://developer.apple.com/forums/thread/724013).

The iOS project contains an actual CredentialProvider target, target dependency, Embed App Extensions phase, extension Info.plist and AutoFill/keychain entitlements. The extension rejects noninteractive access with `userInteractionRequired`. For interactive requests it waits until its view is visible, evaluates biometric authentication with a fresh `LAContext`, then supplies that context to the protected Keychain read. A cancelled or superseded request cannot populate the credential list. Closing the picker discards the in-memory entries. Domain matching is exact (subdomains are separate), and direct identity requests validate both the record ID and service host. Credential identities published to the OS contain service/user/record metadata, never passwords.

On iPhone and iPad, the first successful unlock with biometrics available offers AutoFill for that vault. **Open Settings** enables choosing RW Pass as a system provider. **Enable AutoFill** publishes the vault. **Not now** dismisses the offer for this local file. After an iOS update the app checks that the same file exists in its current Documents directory and keeps the original Keychain identifier.

On mobile, open **Settings → Autofill** to publish or clear the vault and open the system provider settings. Publishing is explicit opt-in and creates a Keychain-protected snapshot independent of the unlocked Rust process. It remains available while the main app is locked/backgrounded. Refresh the snapshot after edits; clear it when disabling AutoFill/removing that vault. The snapshot contains the most recently published vault's entries and is not automatically synchronized by the extension. Disabling the provider in iOS Settings stops suggestions, but use the app's clear operation to remove its Keychain snapshot.

Physical-device setup:

1. Configure the [local Apple signing team](#apple-development-signing). In Xcode, check that Runner and CredentialProvider inherit the same team.
2. Register `wang.ruiz.rwpass` and `wang.ruiz.rwpass.CredentialProvider`, with the AutoFill Credential Provider capability and shared keychain group `$(AppIdentifierPrefix)wang.ruiz.rwpass.shared` on both provisioning profiles.
3. Build/sign on a device with a passcode and enrolled Face ID/Touch ID. Select RW Pass in the system's Password AutoFill/Credential Providers settings, then publish from an unlocked vault.
4. Verify cancellation returns no credential, enrollment change invalidates the item, and the provider still works after the app locks.

Unsigned simulator builds prove compilation, extension embedding and FFI integration; they do not prove physical biometric/Keychain provisioning. Signing failures return explicit errors; no alternate storage path is used.

The iOS scene installs an opaque native privacy cover immediately on resigning active and removes it on activation, independently of Dart background locking. This also covers the recent-app snapshot during biometric prompts without changing authentication state. Both Apple apps declare a local-network usage rationale for LAN SFTP; outgoing TCP is covered by [Apple TN3179](https://developer.apple.com/documentation/technotes/tn3179-understanding-local-network-privacy).

### Apple development signing

Build with `scripts/build-macos.sh --debug` for development or
`scripts/build-macos.sh --release`. Store your own team setting in the ignored
repository-root `.local-notes/apple-signing.xcconfig`:

```xcconfig
RW_PASS_DEVELOPMENT_TEAM = YOUR_TEAM_ID
```

The macOS Debug and Release configurations optionally include this file; Profile
uses the Release configuration. Runner and RunnerTests resolve their development
team from `RW_PASS_DEVELOPMENT_TEAM`, with no account-specific tracked default.
The iOS project imports the same optional file through `Flutter/Signing.xcconfig`
at the project level for Debug, Profile and Release. Runner and CredentialProvider
inherit the same team. Xcode supplies the shared Keychain prefix. Simulator
entitlements do not establish device provisioning. Keep signing identities,
account information, profiles and troubleshooting notes outside tracked files.

Open `app/macos/Runner.xcworkspace` in Xcode and sign in with your own Apple
developer account. Runner and RunnerTests use automatic signing with
**Apple Development**. Keep the registered app identifier `wang.ruiz.rwpass`
consistent, and use a team/profile authorized for the identifier and capabilities.
In **Signing & Capabilities**, enable Keychain Sharing and let Xcode register or
refresh the development provisioning profile. Both macOS entitlement files request
the original Keychain group, `$(AppIdentifierPrefix)wang.ruiz.rwPass`. Its
capitalization must stay unchanged for access to previously stored items.
Keep the Safari App Group unchanged too. The app and Safari extension bundle
IDs use lowercase `rwpass` to match the explicit Apple provisioning profile.
Users of development builds with the previous identifier may need to enable
and pair the Safari extension again. Xcode
supplies authorized application/team identifiers and resolves the prefix from the
profile. Do not fabricate these identifiers or substitute an ad-hoc signature.
See [Apple's Keychain access-group documentation](https://developer.apple.com/documentation/security/sharing-access-to-keychain-items-among-a-collection-of-apps).

Signature/profile verification and protected-item creation do not establish a
successful physical Touch ID roundtrip. Follow the disposable acceptance checks
in [QA.md](QA.md). iOS retains its separate app/extension provisioning setup
above and does not consume this macOS local signing include.

Xcode's Rust phase builds the selected native architectures, combines dylibs with lipo, copies to Contents/Frameworks and signs with the app identity. macOS app sandboxing remains disabled for local/direct builds: reopening persisted external vault paths and sharing the browser companion UNIX socket require ordinary user file access. The existing `.biometryCurrentSet` and passcode-set device-only Keychain protections remain enforced. Apple Development signing is for development; The [Mac App Store archive](DEVELOPMENT.md#mac-app-store-archive) uses a separate sandbox entitlement file. Its Safari helper inherits the sandbox and communicates through the shared App Group and the local socket inside the app container. External Firefox and Chromium hosts are supported by the direct build. The store app requests the vault folder so Rust can create sidecar locks and same-directory temporary files for atomic replacement. Security-scoped bookmarks restore access to that folder and to individually chosen key files. If access lapses, reselect the same folder or file.

Build iOS simulator: `scripts/build-ios.sh --simulator --debug`. Physical unsigned compilation: `scripts/build-ios.sh --release --no-codesign`. The Rust phase selects device/simulator target and force-loads the static archive; linker flags retain/export `rw_call` and `rw_free` for `DynamicLibrary.process()`. Required Rust targets are installed by the build phase. Modern Xcode command-line tools, Flutter, CocoaPods, Rust and compatible SDKs are required. `scripts/configure-apple-projects.rb` idempotently registers source files/targets if project structure is regenerated; normally use checked-in projects directly.

## Android

AES-GCM keys are generated in Android Keystore with per-operation user authentication and invalidation on biometric enrollment changes. API30+ explicitly requests BIOMETRIC_STRONG, and the biometric CryptoObject gates cipher use on every encryption/decryption. Older supported Android versions use the per-operation biometric CryptoObject policy. Preferences contain only IV + authenticated ciphertext; Android backup is disabled. Invalidated/unavailable keys fail rather than replacing a key to bypass authentication.

The AutofillService discovers username/password fields from autofill hints/HTML/input type, returns an authentication PendingIntent and no credentials. It accepts exactly one unambiguous pair from one window; browser fields must inherit the same known web domain. Mixed domains/windows, duplicate forms and conflicting hints are rejected. Text, web and numeric password input types are recognized. The non-exported activity authenticates, decrypts only in memory, matches exact origins, shows the requesting package/claimed service, requires a credential selection and a separate visible sharing confirmation, then returns a dataset to the OS. Common browser packages expose the webDomain; package names alone are not cryptographic domain association, so target approval remains explicit. Other apps match explicit `androidapp://package.name` entry URLs. Saving from autofill is intentionally not implemented; add/edit in the main vault.

The main Android window and Autofill authentication activity use `FLAG_SECURE`, protecting screenshots, screen sharing and recent-app snapshots.

Build: install Rust Android targets and cargo-ndk, set ANDROID_NDK_HOME to your SDK NDK, then run `scripts/build-android.sh --release`. It builds arm64-v8a, armeabi-v7a and x86_64 Rust libraries and packages them as jniLibs. Release currently uses the scaffold debug signing configuration: configure your release keystore before distribution.

## Windows

`scripts/build-windows.ps1` builds Rust and Flutter and packages rw_pass_core.dll alongside the executable. The native method channel implements async Windows Hello verification before storing/reading a current-user DPAPI-encrypted unlock secret. PIN, face or fingerprint follow Windows policy. This is weaker account-level protection: Hello is an application gate, not a cryptographic gate on DPAPI, so read/store require explicit `allowWeak:true`. The encrypted-secret directory has a protected current-user/SYSTEM DACL. Windows OS autofill is unavailable; the separate browser companion uses authenticated loopback transport. Windows build and runtime validation remain pending. See [WINDOWS.md](WINDOWS.md) for the protection boundary, supported API version and required Windows validation.

## Platform validation boundaries

See [the testing guide](QA.md) for automated and device acceptance checks. Build
success, simulator tests and source review do not establish hardware biometric
security or release-signing readiness.

- Linux fingerprint acceptance requires a supported enrolled reader and a working
  Secret Service. It must include successful verification, rejection, cancellation
  and saved-key cleanup.
- macOS Touch ID and iOS shared-Keychain AutoFill require correctly signed apps,
  matching entitlements and compatible enrolled hardware. Exercise physical-device Apple
  biometric/AutoFill success separately; simulator compilation and
  protected-storage denial are not substitutes. The diagnostic
  `scripts/build-ios-keychain-probe.sh` exercises production Keychain ACLs without
  a storage or authentication fallback.
- Android emulator acceptance covers Keystore, cancellation and delivery to the
  independent Autofill fixture. Physical biometric hardware and browser website
  delivery still require device acceptance.
- Windows build/runtime and macOS tray runtime validation remain pending.
- macOS distribution requires appropriate signing/notarization. iOS installation
  requires provisioning for both targets. Android release currently uses debug
  signing and needs a release keystore before distribution.
- Apple multi-architecture builds need compatible Flutter/Xcode tooling. The Rust
  build phase supports universal macOS output through `ARCHS`; device and simulator
  iOS archives are built separately. Intel macOS validation remains pending.

## Repeating the enrolled Android acceptance test

Use a **new disposable AVD**, never a user's existing emulator. An API35 x86_64 emulator supports this acceptance workflow; use its actual device serial in the commands below. Set a disposable lock-screen PIN, enroll fingerprint1 in Android Settings by alternating `adb emu finger remove` / `finger touch 1`, install RW Pass and the separate fixture APK, and enable `wang.ruiz.rw_pass/.RWAutofillService` as the provider. No biometric success is simulated inside RW Pass itself.

1. Build the independent receiving app with `scripts/build-android-autofill-fixture.sh` and install `artifacts/android-autofill-fixture/fixture.apk` on the dedicated emulator. Its credentials are public disposable constants.
2. Run `flutter test integration_test/android_biometric_autofill_test.dart -d emulator-5556 --dart-define=RW_QA_ENROLLED=true --reporter expanded` from `app/`, redirecting output to `artifacts/android-biometric-autofill.log`. Without the opt-in define this interactive test is skipped.
3. Concurrently run `scripts/test-android-biometric-autofill.py --serial emulator-5556 --adb /path/to/adb --log artifacts/android-biometric-autofill.log`. It drives actual system fingerprint prompts and UI consent, checks the receiver's exact username/password comparison, checks encrypted preferences, then verifies cancellation and deletion. Test markers exist only in the integration entrypoint, never in production native channels.
4. Remove the dedicated emulator/test data when finished. Preserve the two logs as evidence. Run independent Flutter integration runners from separate workspace copies to avoid shared generated-kernel/listener collisions.

LAN permission acceptance uses opt-in `app/integration_test/apple_lan_probe_test.dart` with `--dart-define=RW_QA_LAN_HOST=<SSH server you control>`. It executes the actual Rust SSH handshake through the app and returns an untrusted public host fingerprint; it never authenticates or accesses remote files. Allow the OS local-network prompt when shown.

## Linux physical fingerprint acceptance

Run `flutter test integration_test/linux_fingerprint_test.dart -d linux --dart-define=RW_QA_LINUX_FINGERPRINT=true --reporter expanded` from `app/` with an enrolled finger and a working Secret Service. This test is skipped unless explicitly enabled. It displays two physical-touch prompts, creates a unique disposable vault and keyring item, and removes both afterward. Only preferences are isolated; the controller, Rust vault, native bridge, fprintd and Secret Service are real. It also checks that missing weaker-protection consent is rejected. Add `--dart-define=RW_QA_FINGERPRINT_REJECTION=true` to insert an unenrolled-finger attempt between storage and successful retrieval; this must return `fingerprint_no_match` and leave the vault locked. The default test needs two enrolled-finger touches; the rejection variant needs three touches total.

To use it for a real vault, enable **Allow weaker Linux fingerprint unlock** in **Settings → Security**, then open the vault with its master password and select **Enable Fingerprint … unlock**. Future opens can use the fingerprint button.

## Linux display scaling

The Linux launcher (`scripts/launch-linux.sh`, packaged as `launch-rw-pass`) prefers `wayland,x11` when a Wayland session is available. It corrects the inherited `GDK_BACKEND=x11` environment used by some editors, which otherwise bypasses native per-monitor scaling. `RW_PASS_GDK_BACKEND=x11` remains available as an explicit per-app compatibility override. X11 sessions keep their normal backend. No desktop-wide settings are modified. See [GTK Wayland backend documentation](https://docs.gtk.org/gtk3/wayland.html).

The desktop interface-size preference scales controls, spacing, text, menus and dialogs together. System accessibility text scaling is preserved. The default remains 100%; mobile layout is unaffected.


## Linux window-close ordering

Register the desktop bridge before realizing the Flutter view (before adding a
visible `FlView` to a visible GTK window). Flutter installs a consuming
`delete-event` handler during realization; registering ours afterward lets
Flutter exit before close-to-tray or graceful Quit can run. The runner registers
its native channels first, then shows/adds the view. Keep release-launcher
coverage alongside the plain GTK tray fixture: a fixture without `FlView` cannot
detect this ordering regression.

Run `/usr/bin/python3 integration/linux_tray_launcher.py` against the default
release bundle, or pass `--bundle path/to/bundle`. It isolates the profile, display
and session bus and sends real window-manager close requests to the released
Flutter app. See the test docstring for prerequisites.


## Saved biometric keys in the unlock dialog

Opening an existing vault (including a browser-requested unlock) checks saved-key
metadata for that exact file. When a key exists and biometric unlock is permitted,
the visible unlock prompt starts authentication once. **Use password** cancels
the active operation before returning to the password form; **Try again** retries
a rejected scan. The password form offers the existing key rather than the
setup checkbox. Only a confirmed missing key offers setup. New-vault creation
keeps the existing password-first enrollment workflow.

Cancelling before decryption leaves any previously open vault alone. Cancelling
after a core open has started waits for that operation to be locked; stale native
results cannot reopen the cancelled prompt. Reader errors do not delete a saved
key. Successful unlock does not write or enroll another biometric key.
