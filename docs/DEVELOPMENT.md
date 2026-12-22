# RW Pass development

Run commands from the repository root unless a section specifies another directory.
Keep generated release artifacts and test logs under the ignored `artifacts/`
directory. See [Contributing](../CONTRIBUTING.md) for private local settings
and [QA](QA.md) for platform acceptance checks.

- [macOS and iOS builds](#macos-and-ios)
- [Update the Mac app and browser integration](#update-rw-pass-and-its-firefox-bridge-on-macos)
- [Future macOS DMG release](#macos-dmg-release)
- [Chrome Web Store release under Parendum](CHROME_WEB_STORE.md)
- [Desktop versioning](#track-desktop-versions)
- [Linux](#linux) and [Android and Windows](#android-and-windows)
- [Project layout](#project-layout) and [tests](#test)

## macOS and iOS

Install Flutter, Rust, CocoaPods and Xcode on the Mac.

Before the first macOS build, configure your own development team in the ignored
`.local-notes/apple-signing.xcconfig` file using
`RW_PASS_DEVELOPMENT_TEAM = YOUR_TEAM_ID`. Open `app/macos/Runner.xcworkspace`
in Xcode, sign in with your own developer account, and refresh automatic signing
and the Keychain Sharing provisioning profile for Runner if needed. Keep account,
team and profile details in local notes. Protected macOS Keychain access requires
a valid development signature and matching entitlements; an ad-hoc signature is
insufficient. See [native signing setup](NATIVE.md).

```sh
# From the repository root: build and open a local debug app
./scripts/build-macos.sh --debug
open app/build/macos/Build/Products/Debug/rw_pass.app
```

For iterative development, run from the app directory:

```sh
cd app
flutter run -d macos
```

Press `r` for Flutter hot reload and `q` to stop the development session. The Xcode project builds and bundles the Rust core automatically; rebuild after Rust changes. The committed lockfile requires a Flutter SDK that includes Dart 3.11 or later; use an Xcode version supported by that SDK. The project uses `ARCHS_STANDARD` to select supported app architectures and avoid requesting an unsupported `arm64e` Flutter framework.

Release and iOS simulator builds:

```sh
./scripts/build-macos.sh --release
./scripts/build-ios.sh --simulator --debug
```

The checked-in Xcode projects build and link the Rust core automatically. macOS minimum is 12; iOS minimum is 15. The iOS project includes a separately embedded `CredentialProvider.appex`. Physical-device deployment and shared-Keychain autofill need matching developer-team provisioning for the app and extension. See [native setup and limitations](NATIVE.md).

For iOS, Runner and CredentialProvider inherit the same local Apple team.
Follow the [iPhone simulator AutoFill test](QA.md#ios-password-autofill-in-simulator)
to verify the main vault and credential delivery to an independent app.

For a first manual macOS smoke test:

1. Create a disposable vault, add an entry, save, lock and reopen it with the master password; confirm the entry persisted.
2. Enable close-to-tray in **Settings → General**, close the window and reopen it through the menu bar icon.
3. Test opt-in Touch ID unlock on the physical Mac; this still requires manual verification.
4. Then follow [browser setup](BROWSER.md) and test SFTP with a disposable vault and remote path.

### Safari development builds

`./scripts/build-macos.sh --release` builds an optimized local app using
**Apple Development** signing. Xcode embeds the Safari Web Extension in
`Contents/PlugIns/SafariWebExtension.appex` and the Rust helper in
`Contents/MacOS/rw-pass-browser-host`. The app and extension must use the same
development team and shared App Group. Rebuild and reopen the app after changes
to the extension, helper or shared browser sources.

After editing the JavaScript, check an incremental build as well as a clean one.
The Xcode packaging phase declares the generated manifest as an output so that
changes to bundled resources trigger signing. Run the [packaged Safari test](BROWSER.md#validation)
and [manual Safari checks](BROWSER.md#safari-on-macos).

### Update RW Pass and its Firefox bridge on macOS

For a local build tracking `origin/master`, quit RW Pass from the menu bar
using **Quit**. Closing the window can leave the old version running.
From the repository root, check the current branch and local changes with
`git status -sb`. On `master`, run the following commands together to update
the checkout, build the release, refresh the native bridge and open the app.

```sh
git pull --ff-only &&
  ./scripts/build-macos.sh --release &&
  codesign --verify --deep --strict app/build/macos/Build/Products/Release/rw_pass.app &&
  python3 scripts/install-browser-host.py --protocol rw_pass_browser &&
  open app/build/macos/Build/Products/Release/rw_pass.app
```

The app build updates the Safari extension and its helper. The host installer
updates the separate Firefox bridge. Restart Firefox so it uses the new
executable. Check the app version at the bottom of **Settings**.

For an installed [Chromium development build](BROWSER.md#chromium), run
`python3 scripts/package-chromium.py` after updating the shared extension
or Chromium adapter. Reload RW Pass Browser in Chrome and refresh open login
tabs. The Chrome and Firefox host registrations point to the same executable.
Reload Chrome's extension after updating that executable as well.

On first use, [install the signed RW Pass Browser XPI](BROWSER.md#rw-pass-browser)
from `browser/releases/`. In **Settings → Browser**, enable **Allow browser
integration** and select **RW Pass Browser**. Unlock the vault, click **Connect**
in the extension and approve the named connection in RW Pass. App updates
keep the installed extension. Install a new XPI when the extension itself changes.

To launch the existing release from the repository root without rebuilding, run

```sh
open app/build/macos/Build/Products/Release/rw_pass.app
```

## macOS DMG release

**Plan for a future release.** The current build script produces a development-signed
app. Distribution signing, notarization and DMG creation remain release work.
Keep routine builds and updates local.

Plan to publish one signed, notarized DMG through GitHub Releases. Apple supports
[direct distribution of Safari extensions](https://developer.apple.com/documentation/safariservices/distributing-your-safari-web-extension)
inside their containing app. Installing a new RW Pass app also updates its Safari
extension and helper. Firefox keeps its own signed XPI and host registration.

1. **Prepare the release.** Follow [desktop versioning](#track-desktop-versions).
   Use an Apple Developer Program account and a **Developer ID Application**
   certificate. Keep signing identities, profiles and notarization credentials
   out of Git. Store the `notarytool` credentials in Keychain.
2. **Sign the app.** Archive and export for Developer ID distribution. Enable
   Hardened Runtime for the app, extension and helper. Check the custom signing
   steps in `scripts/build-rust-apple.sh`. Sign nested code first, including the
   Rust library, helper, frameworks and Safari extension, then the app. Use secure
   timestamps, preserve the Keychain and App Group entitlements and exclude
   debug permissions. Check each identity with `codesign -dv --verbose=4` and
   verify the exported bundle with `codesign --verify --deep --strict rw_pass.app`.
   [Apple lists the notarization requirements here](https://developer.apple.com/documentation/security/notarizing-macos-software-before-distribution).
3. **Package the app.** Create a read-only compressed UDZO disk image containing
   the exported app and an Applications shortcut. Sign the DMG with Developer ID
   Application and a secure timestamp. For this layout, submit only the final
   DMG to Apple. Follow [Apple’s packaging guide](https://developer.apple.com/documentation/xcode/packaging-mac-software-for-distribution).
4. **Notarize the release candidate.** When ready to submit to Apple, set
   `DMG` to the signed disk image path and `NOTARY_PROFILE` to the Keychain
   profile name. Run `xcrun notarytool submit "$DMG" --keychain-profile "$NOTARY_PROFILE" --wait`.
   Review the submission log. After an **Accepted** result, run
   `xcrun stapler staple "$DMG"` and `xcrun stapler validate "$DMG"`.
5. **Test before publishing.** On a clean Mac, install the downloaded app in
   Applications, eject the image and launch normally with Gatekeeper enabled.
   Test [Safari setup and pairing](BROWSER.md#safari-on-macos), fill, save,
   vault lock, Keychain access and Touch ID using disposable data. Repeat as
   an upgrade, checking that Safari sees the updated extension and the existing
   pairing works. Verify all advertised architectures. Publish the exact tested
   DMG with its SHA-256 checksum and matching source tag.
   For Chrome distribution, also register the native bridge for the verified
   [Chrome Web Store ID](CHROME_WEB_STORE.md#first-draft-and-bridge) and test
   the unlisted installation without Developer mode.

The Mac App Store is an alternative distribution route. It uses App Store
distribution signing and App Review, with equivalent checks during submission.
Apple [requires App Sandbox](https://developer.apple.com/help/glossary/app-sandbox/)
for the containing app. That route requires changes to persisted external vault
access and browser communication described in [Native integration](NATIVE.md).

## Track desktop versions

The app version comes from `app/pubspec.yaml`. Git tags such as `v1.0.0`
identify the source for each release. Use a patch version for fixes, a minor
version for compatible features, or a major version for breaking changes.
Increment the build number after `+` for each release as well. RW Pass Browser
has its own version in `browser/extension/manifest.json`.

To check the newest tagged version from an existing checkout:

```sh
git fetch --tags origin
git tag --list 'v*' --sort=-v:refname | head -n 1
```

The installed version appears at the bottom of **Settings**. On macOS, Finder's
**Get Info** also shows the version. To install a newer tag, check out that tag,
build the release and copy
the new `rw_pass.app` to Applications, replacing the previous app:

```sh
git switch --detach v1.0.0
./scripts/build-macos.sh --release
open app/build/macos/Build/Products/Release
```

## Android and Windows

```sh
# Android: Flutter Android toolchain, Rust targets, cargo-ndk and an NDK
./scripts/build-android.sh --release
```

Android minimum is API 28. The current Android release configuration uses the development signing key; configure your own release signing before distribution.

On Windows with Flutter's Visual Studio desktop prerequisites and Rust MSVC, run `scripts/build-windows.ps1`. See [Windows native integration](WINDOWS.md) for its security model and verification status.

## Linux

Install Flutter, Rust, CMake, Ninja, clang, GTK3 development packages and libsecret development packages. From the repository root, build and package the Linux x64 release:

```sh
./scripts/package-linux.sh
```

The script builds the Rust core and the Flutter release and puts the executable,
libraries, assets and launcher in `artifacts/RW-Pass-<version>-linux-x64.tar.gz`.

See [Linux installation](../README.md#linux) for desktop registration and upgrades.

## Project layout

| Folder | Purpose |
|---|---|
| `core/` | Rust KDBX engine, cryptography integration, random generation, file safety, SFTP/sync, C ABI |
| `app/lib/` | Shared Flutter interface, session controller, worker-isolate FFI, browser bridge |
| `app/{linux,macos,ios,android,windows}/` | Platform runners, protected storage, biometric and autofill code |
| `browser/` | RW Pass extension and Rust native host with official KeePassXC-Browser compatibility |
| `integration/` | Independent KeePassXC/SFTP/browser transport tests |
| `app/integration_test/` | Real Flutter → Rust create/edit/lock/reopen workflow |
| `scripts/` | Build, project configuration and browser registration helpers |
| `references/` | Local upstream source checkouts and [source-analysis notes](../references/README.md) |
| `docs/` | Architecture, platform security, compatibility and testing guides |

## Test

```sh
cargo test --manifest-path core/Cargo.toml
cargo clippy --manifest-path core/Cargo.toml --all-targets -- -D warnings
cargo test --manifest-path browser/host/Cargo.toml
cd app
flutter analyze
flutter test
flutter test integration_test/vault_flow_test.dart -d linux
```

From the repository root, `python3 integration/core_interop.py` exercises the built C ABI against an independently installed `keepassxc-cli`. `integration/sftp_smoke.py` documents its disposable OpenSSH server arguments. Browser transport verification uses `dart --enable-asserts integration/browser_bridge_smoke.dart` after building the release browser host; use a temporary HOME so it cannot interfere with a running app.

`python3 integration/sftp_managed_key.py /path/to/librw_pass_core.so` starts a temporary loopback-only OpenSSH server and verifies managed-key generation/reuse, public-key authorization, pinned-host rejection, encrypted upload/download and existing external-key compatibility. It requires OpenSSH tools and leaves personal SSH configuration and vaults untouched.
