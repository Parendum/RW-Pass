# RW Pass Flutter application

The shared UI lives in `lib/`; encryption, KDBX parsing/writing, password generation and SFTP run in the separate `../core/` Rust library. Native platform runners provide protected unlock storage and mobile autofill.

Build from the repository's scripts so the Rust library is included:

- Linux: `../scripts/build-linux.sh --release`
- macOS: `../scripts/build-macos.sh --release`
- iOS simulator: `../scripts/build-ios.sh --simulator --debug`
- Android: `../scripts/build-android.sh --release`

Read the [project README](../README.md), [native integration notes](../docs/NATIVE.md), and [testing guide](../docs/QA.md) before running platform-specific features. Unit/widget tests use `flutter test`; the `integration_test/` tests exercise the real linked Rust library on a device/desktop runner.
