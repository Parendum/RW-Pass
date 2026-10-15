#!/usr/bin/env bash
# Builds a separate receiver app with public disposable data; never ships in RW Pass.
set -euo pipefail
cd "$(dirname "$0")/.."
sdk="${ANDROID_SDK_ROOT:-${ANDROID_HOME:-$HOME/Android/Sdk}}"
build_tools="${RW_ANDROID_BUILD_TOOLS:-35.0.0}"
tools="$sdk/build-tools/$build_tools"
android="$sdk/platforms/android-35/android.jar"
out="$PWD/artifacts/android-autofill-fixture"
mkdir -p "$out/classes" "$out/dex"
"$tools/aapt2" link -I "$android" --manifest tests/android-autofill-fixture/AndroidManifest.xml -o "$out/unsigned.apk"
javac -source 11 -target 11 -classpath "$android" -d "$out/classes" tests/android-autofill-fixture/src/wang/ruiz/rwpass/fixture/LoginActivity.java
"$tools/d8" --lib "$android" --output "$out/dex" "$out/classes/wang/ruiz/rwpass/fixture/LoginActivity.class"
(cd "$out/dex" && zip -q -j "$out/unsigned.apk" classes.dex)
"$tools/zipalign" -f 4 "$out/unsigned.apk" "$out/aligned.apk"
if [[ ! -f "$out/qa.keystore" ]]; then
  keytool -genkeypair -keystore "$out/qa.keystore" -storepass android -keypass android -alias qa -keyalg RSA -validity 30 -dname 'CN=Disposable RW Pass QA'
fi
"$tools/apksigner" sign --ks "$out/qa.keystore" --ks-pass pass:android --key-pass pass:android --out "$out/fixture.apk" "$out/aligned.apk"
printf '%s\n' "$out/fixture.apk"
