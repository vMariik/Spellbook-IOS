#!/usr/bin/env bash
# Generates the Android project files (only the first time) and makes sure the
# app is allowed to use the internet. Safe to run more than once.
set -euo pipefail
cd "$(dirname "$0")/.."

if [ ! -f android/app/src/main/AndroidManifest.xml ]; then
  flutter create . --platforms android --org com.folioreader --project-name folio_reader
fi

# flutter create adds a counter-app test we don't want.
if [ -f test/widget_test.dart ] && grep -q "MyApp" test/widget_test.dart; then
  rm test/widget_test.dart
fi

MANIFEST=android/app/src/main/AndroidManifest.xml

# Internet permission (release builds don't get it by default).
if ! grep -q 'android.permission.INTERNET' "$MANIFEST"; then
  perl -0pi -e 's#(\s*)<application#$1<uses-permission android:name="android.permission.INTERNET"/>$1<application#' "$MANIFEST"
fi

# Allow plain http:// sites as well as https://.
if ! grep -q 'usesCleartextTraffic' "$MANIFEST"; then
  perl -0pi -e 's#<application#<application android:usesCleartextTraffic="true"#' "$MANIFEST"
fi

# Friendly app name on the home screen.
perl -0pi -e 's#android:label="folio_reader"#android:label="Folio Reader"#' "$MANIFEST"

echo "Android project ready."
