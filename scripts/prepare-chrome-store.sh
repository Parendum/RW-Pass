#!/bin/sh
# Build the upload from exactly the source archive offered with it.
set -eu
cd "$(dirname "$0")/.."
commit=$(git rev-parse HEAD)
if ! git diff --quiet "$commit" -- browser/extension browser/chromium browser/host scripts integration/chromium; then
    echo 'Commit release inputs before exporting HEAD.' >&2
    exit 1
fi
out="$PWD/artifacts/chrome-store"
mkdir -p "$out"
tmp=$(mktemp -d "$out/build.XXXXXX")
trap 'rm -rf "$tmp"' EXIT
version=$(git show "$commit:browser/extension/manifest.json" | python3 -c 'import json,sys; print(json.load(sys.stdin)["version"])')
source="rw-pass-browser-$version-source.zip"
kit="rw-pass-browser-$version-review.zip"
git archive --format=zip --output="$tmp/$source" "$commit" -- \
    LICENSE browser/extension browser/chromium/icons browser/chromium/worker.js \
    browser/chromium/store scripts/package-chromium.py scripts/chrome_store.py
git archive --format=zip --output="$tmp/$kit" "$commit" -- \
    LICENSE browser/host/Cargo.toml browser/host/Cargo.lock browser/host/src \
    scripts/install-browser-host.py integration/chromium/fixture.py
python3 -m zipfile -e "$tmp/$source" "$tmp/source"
python3 "$tmp/source/scripts/package-chromium.py" --store
result="$tmp/source/artifacts/chrome-store"
zip="rw-pass-browser-$version.zip"
python3 -m zipfile -e "$result/$zip" "$tmp/extension"
node integration/chromium/worker.cjs "$tmp/extension"
node integration/chromium/popup.cjs "$tmp/extension"
cp "$result/"* "$tmp/$source" "$tmp/$kit" "$out/"
cp "$tmp/source/browser/chromium/store/listing.md" "$tmp/source/browser/chromium/store/review.md" "$out/"
printf 'Commit %s\nUpload only %s/%s\n' "$commit" "$out" "$zip"
