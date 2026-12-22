# Test instructions for Chrome Web Store

RW Pass Browser requires a local desktop app and native messaging host. No
website account or personal vault is needed. Use a disposable macOS account
with Chrome, Python 3, Rust/Cargo and Xcode Command Line Tools.

1. Download the tested RW Pass desktop build from `<DESKTOP_HTTPS_URL>` and
   install it at `/Applications/rw_pass.app`. Extract `<REVIEW_KIT_HTTPS_URL>`.
   Run these commands from the kit directory. The first builds the native
   bridge and registers it for the reviewed Chrome ID. The second creates
   a test vault and starts a loopback-only login form. Leave it running.

```sh
python3 scripts/install-browser-host.py --protocol rw_pass_browser --chromium-target chrome --chrome-store-id <STORE_ID>
python3 integration/chromium/fixture.py /Applications/rw_pass.app/Contents/Frameworks/librw_pass_core.dylib
```

2. Open RW Pass. In Settings → Browser enable Allow browser integration and
   select RW Pass Browser. Open `artifacts/chromium/Chrome-QA.kdbx` from
   the kit directory with the public test password `Chromium-Test-Only-42`.
3. With the reviewed extension installed, visit `http://127.0.0.1:48657/`.
   Click Connect in the extension and approve a connection named Chrome Review
   in RW Pass. Refresh the page.
4. Choose `tester@example.org` in the username field. The page should show
   “PASS - test login filled”. Choose the code icon and approve a fresh
   one-time code in RW Pass. Expect “PASS - six digits”. Nothing is submitted.
5. Check `http://localhost:48657/` for no match. Lock RW Pass and reload the
   original page. No login should be offered until the vault is unlocked.
6. Stop the fixture with Ctrl+C and discard the test account and files.
