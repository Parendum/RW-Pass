# RW Pass Browser on Chrome Web Store

[Public extension privacy policy](https://parendum.github.io/RW-Pass/en/browser/privacy/) ·
[Support](https://parendum.github.io/RW-Pass/en/support/) ·
[Versioned sources and review kit](https://parendum.github.io/RW-Pass/en/licenses/#source) ·
[Site deployment and release checks](../website/README.md)

Publish under **Parendum**, **Free**, **Distribution → Visibility → Unlisted**.
Anyone who receives the URL can install the extension, including people who
receive a forwarded link. Chrome still reviews the item. Each profile needs
a native bridge and separate approval in the desktop app. The ZIP cannot set
visibility, publisher or release timing.

## Produce a release

Use a clean checkout of the intended release commit, Python 3.9+, Git, a POSIX
shell and Node.js 22+. Follow the [store checks](QA.md#chrome-web-store-package).
For a local preview run `python3 scripts/package-chromium.py --store`. For
submission, export the committed inputs and test the actual archive.

```sh
./scripts/prepare-chrome-store.sh
```

Files appear in `artifacts/chrome-store/`. Keep generated files out of Git.

| File | Destination |
| --- | --- |
| `rw-pass-browser-VERSION.zip` | **Only upload this file** as the extension. Manifest V3 at the root, no development key or native binary. |
| `*.zip.sha256` | Verify locally and record alongside the commit and item ID. |
| `*-source.zip` | Provide the matching extension sources and build scripts to recipients. Include the GPLv3 notices and upstream source references. Extract and run `python3 scripts/package-chromium.py --store` to rebuild. |
| `*-review.zip` | Companion source kit for testers. Includes the native host installer, Rust sources and the synthetic fixture. Provide the tested desktop app separately. |
| `listing.md`, `review.md` | Dashboard copy. Substitute the verified download links before use. |
| `store-128.png` | Listing icon. Original RW Pass SVG rendered at 96 × 96 with 16 px transparent padding. |
| `en-*.png`, `es-*.png` | Generate with the [browser check](QA.md#chrome-web-store-package). Use the matching pair for each language. |
| `privacy.html`, `help.html` | Host together at stable public HTTPS URLs managed by Parendum. Both are also available offline inside the extension. |

For a new upload increase the numeric version in `browser/extension/manifest.json`
above the last uploaded version. This is shared with the development, Firefox
and Safari sources. The signed Firefox XPI remains a separate release. Use the
same store item for all updates to keep its identity and existing pairings.

## First draft and bridge

1. Sign in to the [developer dashboard](https://chrome.google.com/webstore/devconsole/)
   using Parendum's Google publisher account. Confirm the publisher identity,
   registration, verified contact email, two-step verification and the applicable
   trader declaration. Keep account data and tokens out of Git.
2. Select Parendum and open the existing **RW Pass Browser** item
   `lgjckoaefalplkebalkheaklbbefgmlo`. For updates use **Package → Upload new
   package** on this same item. Verify the ID matches `FORK_CHROME` in
   `scripts/install-browser-host.py` before updating the registration.
3. From the repository or extracted review kit, as the OS user running Chrome,
   preview and install the bridge with Python and Rust/Cargo.

```sh
python3 scripts/install-browser-host.py --protocol rw_pass_browser --chromium-target chrome --dry-run
python3 scripts/install-browser-host.py --protocol rw_pass_browser --chromium-target chrome
```

This replaces the RW Pass Browser allowlist for Chrome with the single store
origin. The optional legacy `--chrome-store-id` argument checks the pinned ID.
For development, `python3 scripts/package-chromium.py --install chrome` adds
the unpacked ID alongside the store ID. Use separate profiles. Disable the
unpacked copy, connect the store version under a new name, test it, revoke the
old pairing in RW Pass and rerun the store-only installer. Keep pairing secrets
in their original profile. Other browser registrations are independent.

To test a draft locally, download the **public** key from **Package → View
public key** and add its base64 body as `key` in a disposable extracted
manifest. Load that copy and verify the ID under `chrome://extensions`. Keep
the original upload unchanged. Use an isolated OS account for this test.

## Dashboard checklist

- Complete **Store listing** using [the English and Spanish copy](../browser/chromium/store/listing.md).
  Use the live support page and provide the matching source download alongside
  the listing. Ensure users can obtain RW Pass desktop and the bridge before
  sharing the listing. Do not point reviewers to a private checkout.
- Complete **Privacy** with the purpose, permission justifications and data
  disclosures below. Review the [policy](../browser/chromium/store/privacy.html)
  against the shipped version and Parendum's practices. Publish it on the
  product website, link it from the support page and verify both URLs while
  signed out. Supply the actual policy URL in the dashboard.
- In **Test instructions**, paste the [review procedure](../browser/chromium/store/review.md)
  after replacing the download URLs. Check it on a clean machine first.
  The app must run outside the build machine. Keep review downloads accessible
  throughout review.
- Select **Unlisted**, confirm intended regions and disable automatic publication
  after approval for a controlled first release. Recheck the publisher and
  visibility in the submission summary. Submit for review when authorized.
- After approval, publish, copy the dashboard's listing URL and test **Add to
  Chrome** in a clean profile with Developer mode off. Repeat the positive,
  negative and lock checks before sharing. Record the final URL in
  [browser setup](BROWSER.md#chromium) and wire the ID into desktop packaging.
  A rollback requires a corrected package with a higher version.

## Privacy fields

**Single purpose** — Connect Chrome sign-in forms to a locally paired RW Pass
desktop vault to find, fill and save the user's login credentials.

**Remote code** — No. The ZIP contains the worker, content scripts, libraries
and interface. The local companion exchanges data through native messaging.
The extension does not fetch executable code or evaluate server instructions.

| Permission | Justification for the dashboard |
| --- | --- |
| `nativeMessaging` | Send page and form URLs and login requests to the local RW Pass bridge and receive matching entries from the paired vault. |
| `storage` | Keep preferences, site rules and profile pairing keys locally. Preserve submitted login values temporarily across redirects using session storage. |
| `contextMenus` | Let the user fill a login, password or one-time code or request saving from a field's context menu. |
| `notifications` | Alert the user when multiple entries match an HTTP authentication request and selection is needed. |
| `webNavigation` | Track form submissions, redirects and reloads to clear stale matches and associate a save prompt with the correct navigation. |
| `webRequest` | When HTTP authentication is enabled, detect authentication challenges and clean up completed or failed requests. |
| `webRequestAuthProvider` | Respond asynchronously to HTTP authentication challenges with matching credentials when the user has enabled this feature. |
| `alarms` | Retry a disconnected local bridge after the service worker may have gone idle. |
| `privacy` (optional) | Only when requested by the user, disable or restore Chrome's built-in password saving to avoid duplicate prompts. |
| `http://*/*`, `https://*/*` | Detect login forms in pages and frames, check page and form URLs against the vault and fill the chosen fields. Users choose their own sites, including local HTTP services. |

**Data usage** — Disclose personally identifiable information (usernames,
emails), authentication information (passwords, pairing material, one-time
codes), web history (visited URLs), user activity (form interaction and
navigation) and website content (login fields and values). Include local
processing. No advertising, sale, credit evaluation or unrelated transfers.
Confirm the Limited Use certifications only after the publisher has verified
the actual release and data flows.

[Google publishing steps](https://developer.chrome.com/docs/webstore/publish) ·
[Visibility](https://developer.chrome.com/docs/webstore/cws-dashboard-distribution) ·
[Privacy](https://developer.chrome.com/docs/webstore/cws-dashboard-privacy) ·
[User data FAQ](https://developer.chrome.com/docs/webstore/program-policies/user-data-faq) ·
[Images](https://developer.chrome.com/docs/webstore/images) ·
[Store ID](https://developer.chrome.com/docs/extensions/reference/manifest/key) ·
[Native messaging](https://developer.chrome.com/docs/extensions/develop/concepts/native-messaging)
