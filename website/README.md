# RW Pass website

GitHub Pages serves the root of `gh-pages` at <https://rwpass.parendum.com/>.
The default branch stores the site generator, copy and assets. Nothing under
`artifacts/` is published automatically. Only the generated website tree goes
to the Pages branch. No app, store upload, token or deployment key is required.

## Edit, build and test

Use a full Git clone, a POSIX shell, Python 3.10+, Node.js 22+ and Git.
The browser source kits are reproduced from the pinned release commit in a
temporary checkout. Review a new commit before pinning it, since this runs
its packaging script. The website itself needs no JavaScript or third-party requests.

Each file under `es/` or `en/` has a plain title on the first line, a plain
description on the second and an HTML fragment below. Keep both languages
in sync. Links such as `{{support}}` are relative to the generated page.
The route table in `build.py` controls the sitemap, language switcher and navigation.
Keep existing paths stable. The English equivalent of each page lives under
`/en/`. Manrope is served locally under OFL 1.1. The vault illustration was
modelled for RW Pass using the project logo as reference.

From the project root, run

```sh
python3 website/build.py
python3 website/check.py
python3 -m http.server 8745 --bind 127.0.0.1 --directory artifacts/website
```

Open <http://127.0.0.1:8745/>. Check both languages, narrow screens, keyboard
focus, FAQ expansion, external links and the packages on the licenses page.
The default build includes the custom domain. Use the same command for updates.

## Deploy an update

Commit and push the source changes to master first. Use a fresh clone of the
published branch and inspect its diff. The following commands need rsync.
Only use the generated directory as the source. Never copy the project root.

```sh
set -e
python3 website/check.py
publish_dir=$(mktemp -d)
git clone --single-branch --branch gh-pages git@github.com:Parendum/RW-Pass.git "$publish_dir"
rsync -a --delete --exclude=.git/ artifacts/website/ "$publish_dir/"
git -C "$publish_dir" add -f -A
git -C "$publish_dir" diff --cached --stat
git -C "$publish_dir" commit -m "Update RW Pass site from $(git rev-parse --short HEAD)"
git -C "$publish_dir" push origin gh-pages
```

Wait for the Pages deployment in GitHub Actions, then run
`python3 website/check.py --live` to compare all public pages, assets and archives
over HTTPS without credentials. If a changed file is still cached, retry after
the CDN refresh. For rollback, revert the relevant deployment commit in the
Pages clone and push the new commit. Preserve the active CNAME during rollback.
GitHub Pages must use Deploy from a branch, gh-pages, / (root), Enforce HTTPS.

## Domain and HTTPS

The Pages domain is `rwpass.parendum.com`. Keep the CNAME at the root of
the published branch and the OVH `rwpass` CNAME pointing to
`parendum.github.io.` (TTL 3600). Do not change the apex or wildcard.
The generator sets the canonical links, alternates, Open Graph, robots.txt
and sitemap from this domain. Only use `--no-custom-domain` to preview a
return to the project path. Publishing that build would remove the CNAME.

Check DNS and the certificate after a change with

```sh
dig +short rwpass.parendum.com CNAME
gh api repos/Parendum/RW-Pass/pages --jq '[.cname,.https_certificate,.https_enforced]'
curl -IL https://parendum.github.io/RW-Pass/en/browser/privacy/
python3 website/check.py --live
```

For a future change, [verify ownership in the organization](https://docs.github.com/en/pages/configuring-a-custom-domain-for-your-github-pages-site/verifying-your-custom-domain-for-github-pages),
associate the new hostname with Pages before pointing DNS at GitHub, then
wait for a valid certificate and enforce HTTPS. Update the repository
homepage, README, store guide and external listings after testing redirects.
See [GitHub's DNS guide](https://docs.github.com/en/pages/configuring-a-custom-domain-for-your-github-pages-site/managing-a-custom-domain-for-your-github-pages-site).

## Release and legal review

- After publishing a signed and notarized Mac release, update `MAC_VERSION`
  in `build.py`. Check the system requirements in both languages and verify
  the DMG, its `.sha256` file and the matching GitHub tag before deployment.
  The home and download buttons link directly to the GitHub release asset.
  Keep installers out of the Pages branch.

- Chrome 1.10.4.1 is pinned to 9ebfc2f. Compare the exact uploaded ZIP to
  [SHA256SUMS](https://rwpass.parendum.com/static/SHA256SUMS.txt) before
  using the source and review URLs. The kit contains a bridge installer and a
  synthetic fixture. Provide the tested desktop build separately and complete
  [Chrome review instructions](../docs/CHROME_WEB_STORE.md). Check the actual
  permission declarations, Limited Use, the publisher identity and visibility.
- Keep old source kits accessible when shipping a new version. Archive the
  previous source ZIP, kit and checksum list under their versioned names before
  changing `sources.py`. Add a new pinned commit, package version, expected hash
  and links in both license pages. Git compression can differ across platforms.
  Before deploying an unrelated change, compare the uncompressed kit contents
  with the published files. If identical, keep both original ZIPs and their
  SHA256SUMS.txt in the generated tree and run the checks again.
  Firefox's signed 1.10.4.1 is a different
  build from 154903c. Verify each distributed binary against its own source,
  licenses, third-party notices and build instructions. Audit the full native,
  Rust, Flutter and extension dependency notices per release.
- Link only tested installers or confirmed store URLs. Keep the unlisted Chrome
  installation link out of public navigation unless distribution changes.
  Verify signatures, provisioning, native bridge, biometrics and autofill on
  real target devices. Complete Apple privacy disclosures, Google Play Data
  safety and the in-app policy links against each actual build.
- Have counsel validate the publisher and registered address, support email
  processing basis, actual retention, mail providers, international transfers,
  hosting disclosures, rights procedure, consumer terms and license notices.
  Recheck both privacy policies whenever permissions, sync, analytics, support
  or accounts change. Corporate references are linked in the legal notice.
