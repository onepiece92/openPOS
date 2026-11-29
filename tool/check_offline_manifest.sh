#!/usr/bin/env bash
# Merges the Android manifests (no signing, no keystore needed) and asserts:
#   offline release: NO android.permission.INTERNET
#   cloud release:   HAS android.permission.INTERNET
# Run from anywhere; needs a JDK 17 (set JAVA_HOME) and the Android SDK.
set -euo pipefail
cd "$(dirname "$0")/.."
flutter pub get >/dev/null
# gradlew and local.properties are git-ignored; this generates them (no build).
[ -x android/gradlew ] || flutter build apk --config-only --flavor offline >/dev/null
cd android
fail=0
check() { # flavor Capitalised, expect present|absent
  local f="$1" expect="$2" lower
  lower="$(echo "${f:0:1}" | tr A-Z a-z)${f:1}"
  ./gradlew -q ":app:process${f}ReleaseMainManifest" >/dev/null
  local m="../build/app/intermediates/merged_manifest/${lower}Release/process${f}ReleaseMainManifest/AndroidManifest.xml"
  [ -f "$m" ] || m="$(find ../build/app/intermediates -path "*${lower}Release*" -name AndroidManifest.xml | head -1)"
  if grep -q 'android.permission.INTERNET' "$m"; then has=present; else has=absent; fi
  if [ "$has" = "$expect" ]; then echo "OK   $lower release: INTERNET $has"
  else echo "FAIL $lower release: INTERNET $has (expected $expect)"; fail=1; fi
  # The offline build must not ask for network state either.
  if [ "$expect" = absent ] && grep -q 'android.permission.ACCESS_NETWORK_STATE' "$m"; then
    echo "FAIL $lower release: ACCESS_NETWORK_STATE present (expected absent)"; fail=1
  fi
}
check Offline absent
check Cloud present
exit $fail
