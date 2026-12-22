# Development

See [docs/DEVELOPMENT.md](docs/DEVELOPMENT.md) for builds, tests, versioning
and release procedures. Follow [CONTRIBUTING.md](CONTRIBUTING.md) for private
signing configuration and generated artifacts.

## macOS updates

When updating a local macOS build from `master`, follow the
[update procedure](docs/DEVELOPMENT.md#update-rw-pass-and-its-firefox-bridge-on-macos).
The signed app includes RW Pass Browser for Safari and its helper. Verify the
bundle and follow the [Safari checks](docs/BROWSER.md#safari-on-macos).
Firefox uses RW Pass Browser with a separately installed native bridge.
Refresh that bridge after rebuilding the app.

For a future distribution release, follow the
[macOS DMG checklist](docs/DEVELOPMENT.md#macos-dmg-release).

For Chrome Web Store releases, follow the [Parendum checklist](docs/CHROME_WEB_STORE.md).
Build from committed sources with `./scripts/prepare-chrome-store.sh`. Keep the
store item **Unlisted** and use its assigned ID for the native bridge.
