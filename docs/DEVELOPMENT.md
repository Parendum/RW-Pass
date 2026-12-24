# RW Pass development

Run commands from the repository root unless a section specifies another directory.
Keep generated release artifacts and test logs under the ignored `artifacts/`
directory. See [Contributing](../CONTRIBUTING.md) for private local settings
and [QA](QA.md) for platform acceptance checks.

- [macOS and iOS builds](#macos-and-ios)
- [Update the Mac app and browser integration](#update-rw-pass-and-its-firefox-bridge-on-macos)
- [macOS DMG release](#macos-dmg-release)
- [Mac App Store archive](#mac-app-store-archive)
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

Before archiving for TestFlight, run
`./scripts/build-ios.sh --release --config-only --no-codesign` and open
`app/ios/Runner.xcworkspace`. Pass `--build-number=N` to the script to override
the build number for both iOS targets. Repeat this setup after changing plugins.
The script selects CocoaPods for iOS so that the Podfile can disable the
unused media and audio pickers. The Swift package shipped by file_picker 10
always links camera, photo and location APIs and can trigger ITMS-90683.
If Flutter has an explicit global Swift Package Manager override, check
`flutter config --list` and clear that override before running the script.
Check the archive for the document picker and the absence of DKCamera and
DKImagePickerController before uploading. Verify KDBX import and export in Files.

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

Run each phase separately. Only the notarization phase uploads software to
Apple. Keep the disk image, profiles, credentials and logs out of Git. The
release assets belong on GitHub Releases. The app includes the
[Safari extension](https://developer.apple.com/documentation/safariservices/distributing-your-safari-web-extension)
and its helper. Firefox and Chromium require their own host registrations.

1. Follow [desktop versioning](#track-desktop-versions). Commit the version
   and build number before archiving. Use a clean checkout configured for
   the intended Apple team. Run `./scripts/package-macos.sh archive` to build
   a universal archive with Hardened Runtime. The output directory is
   `artifacts/macos/<version>+<build>/`. Preserve the source commit recorded
   there. The archive still uses development signing.
2. Install a **Developer ID Application** identity with its matching private
   key in the login Keychain. A public certificate from a different Mac
   requires the private key from the Mac that generated its signing request.
   If a new certificate is needed, generate a CSR on the release Mac and ask
   the [Account Holder](https://developer.apple.com/help/account/certificates/create-developer-id-certificates/)
   to issue it. Ensure Xcode can provision the app for Developer ID distribution.
   If Xcode cannot create the profile automatically, generate a Mac Developer ID
   profile for the explicit `wang.ruiz.rwpass` App ID and the same certificate
   in Apple Developer. Install it locally and set `RW_PASS_MACOS_PROFILE` to
   the profile name or UUID in the packaging shell. Preserve the case of the
   [Keychain and Safari groups](NATIVE.md) when checking the export.
3. Set up the Finder layout tool once per checkout.

   ```sh
   python3 -m venv artifacts/macos/installer-tools
   artifacts/macos/installer-tools/bin/pip install dmgbuild==1.6.5
   ```

   Run `./scripts/package-macos.sh package`. This exports the archive using
   Xcode, verifies the team, timestamps, architectures, Hardened Runtime and
   bundle signatures, and signs the compressed UDZO image. Inspect the exported
   app and Safari extension with `codesign -d --entitlements -` on each
   bundle. Check the shared App Group, the app's Keychain group and absence
   of debug permissions. Run the [packaged Safari test](BROWSER.md#validation)
   against `distribution/rw_pass.app` in the output directory.
   Open the DMG directly and check that the Finder window shows both icons
   and the version. Keep point coordinates in `scripts/dmg-settings.py` and
   the 1× and 2× renderer in `scripts/dmg-background.swift` in sync.
   The disk image names the app `RW Pass.app` for a stable
   [MCP path](MCP.md#connect-an-agent) in Applications.
4. Configure `xcrun notarytool store-credentials` interactively and export
   `NOTARY_PROFILE` with that Keychain profile name. For an App Store
   Connect team API key, set `NOTARY_KEY_PATH`, `NOTARY_KEY_ID` and
   `NOTARY_ISSUER` in the release shell instead. Keep the key outside the
   repository. Run
   `./scripts/package-macos.sh notarize` to submit **only the final DMG**,
   wait for acceptance, fetch the log, staple the ticket and validate
   Gatekeeper and the SHA-256 checksum. Review `notary-log.json`.
   If interrupted, check the submission ID with `xcrun notarytool history`
   and `info` using the same profile before retrying. After manual stapling
   of an accepted image, run `./scripts/package-macos.sh validate`.
   See [notarization requirements](https://developer.apple.com/documentation/security/notarizing-macos-software-before-distribution)
   and [packaging guidance](https://developer.apple.com/documentation/xcode/packaging-mac-software-for-distribution).
5. On a clean Mac, install the app in Applications, eject the image and launch
   with Gatekeeper enabled. Test [Safari](BROWSER.md#safari-on-macos), fill,
   save, vault lock, Keychain access and Touch ID using disposable data.
   Repeat as an upgrade and check that pairing survives. Test both supported
   architectures. For Chrome, register the bridge for the verified
   [Chrome Web Store ID](CHROME_WEB_STORE.md#first-draft-and-bridge) and test
   the unlisted installation without Developer mode.
6. After Apple acceptance and release checks, tag the recorded source commit
   as `v<version>`. Attach the tested DMG and its `.sha256` file to that
   GitHub release. Verify the checksum against a fresh download.

## Mac App Store archive

Use a fresh positive build number for each upload. From the repository root,
run `./scripts/archive-mac-store.sh N` with that number in place of `N`.
The script selects App Sandbox for Runner and sandbox inheritance for its
Safari helper. It checks signatures, entitlements, the build number and both
architectures. Run `./scripts/archive-mac-store.sh N --verify` to repeat these
checks on an existing archive. Local builds and the DMG retain their direct
distribution configuration.

Both variants use `wang.ruiz.rwpass` and may share the same marketing
version. To check the behavior of a signed build, inspect the main app
bundle, since the Safari extension is sandboxed in both variants.

```sh
codesign -d --entitlements :- "/path/to/rw_pass.app" 2>/dev/null | plutil -p - | grep 'com.apple.security.app-sandbox'
```

The main app reads this entitlement at launch. A value of `true` enables
the sandboxed file access and Safari integration used for TestFlight and
the Mac App Store. A value of `false` selects the local and DMG behavior.
The entitlement describes runtime restrictions and cannot prove where the
user obtained the app.

Open `artifacts/asc-mac-<version>/RW-Pass-N.xcarchive` in Xcode Organizer.
Check the team and bundle ID, then choose Distribute App → Custom →
App Store Connect → Upload. Include symbols, keep the archived version and
build number, and use automatic signing. Check processing in TestFlight
before selecting the build in the macOS draft. Uploading and submitting
for App Review are separate actions.

Answer the export questionnaire in App Store Connect while the encryption
documentation is pending. RW Pass implements standard cryptography outside
the OS. Include France and associate the approved French declaration with
each applicable build. Never set `ITSAppUsesNonExemptEncryption` to false
to bypass the questionnaire. If automating this later, use the matching
Apple-issued export compliance code and keep it outside version control.
See [Apple’s export compliance workflow](https://developer.apple.com/help/app-store-connect/manage-app-information/overview-of-export-compliance/).

Test with a disposable KDBX in a separate folder. Cancel the folder prompt
once to check that no vault is created. Then allow that folder, create an
entry, save, quit and reopen the same vault. Test a separate key file,
SFTP cache download, Save Copy and the Safari extension. The standalone
Firefox and Chromium hosts use the direct distribution build.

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
| `mcp/` | [Local MCP stdio helper](MCP.md) bundled by direct desktop builds. See [MCP tests](QA.md#local-mcp). |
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
