# Contributing

Commit product code, reusable documentation and synthetic test data. Examples
should use reserved domains such as `example.org` or `example.test`; scripts should
accept environment-specific paths and servers as arguments or environment variables.

Keep workstation inventories, private network addresses, account details, signing
configuration and session notes in `.local-notes/` at the repository root. This
directory is ignored by Git. Local `.env` files are also ignored; `.env.example`
may contain placeholders only. Ignoring a file does not encrypt it or remove
previously committed versions.

Store generated builds, screenshots and test logs under the ignored `artifacts/`
directory. Use disposable vaults, browser profiles, accounts and test servers for
acceptance tests. Never commit real vault contents, credentials, private keys or
screenshots of personal entries. The public upstream vault fixtures and the
loopback-only test SSH identity are documented in `core/tests/fixtures/README.md`.

Before committing, inspect `git diff --cached` and the staged file list, including
binary assets and their metadata. Public bundle IDs, extension IDs and upstream
license/author attributions are product metadata and must remain consistent.
Record reproducible testing instructions and product limitations in `docs/QA.md`;
keep machine-specific results and troubleshooting history in local notes.

## License

Original contributions are provided under the project's [MIT License](LICENSE),
including code, documentation and artwork. Only contribute material you have the
right to license this way. Preserve existing copyright and license notices when
changing or adding third-party code or data; record its provenance and license.
