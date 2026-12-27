#!/usr/bin/env bash
# Installs an APK on the connected device or emulator, opens the app cold
# and leaves it open for a while. Fails when it does not install, does not
# come to the front, stops, or reports an error. Leaves screen.png and
# logcat.txt in the folder given.
#
#   tool/smoke_test.sh app.apk [output-folder] [seconds]
set -euo pipefail
apk="$1" out="${2:-.}" seconds="${3:-45}"
package=dev.hindsight.hindsight
mkdir -p "$out"

adb wait-for-device
adb uninstall "$package" > /dev/null 2>&1 || true
adb install "$apk"
adb logcat -c || true
adb shell am start -W -n "$package/.MainActivity" | tee "$out/start.txt"
grep -q '^Status: ok' "$out/start.txt" || { echo "::error title=Smoke test::the app did not open"; exit 1; }

first=$(adb shell pidof "$package" | tr -d '\r' || true)
sleep "$seconds"
adb exec-out screencap -p > "$out/screen.png" || true
adb logcat -d > "$out/logcat.txt"
now=$(adb shell pidof "$package" | tr -d '\r' || true)

if [ -z "$now" ] || [ "$first" != "$now" ]; then
  echo "::error title=Smoke test::the app stopped within $seconds seconds"
  grep -E "FATAL|AndroidRuntime|DEBUG  |flutter" "$out/logcat.txt" | tail -60
  exit 1
fi
if grep -E "FATAL EXCEPTION|E/flutter|E flutter|ANR in $package" "$out/logcat.txt" > "$out/errors.txt"; then
  echo "::error title=Smoke test::the app reported errors"
  tail -60 "$out/errors.txt"
  exit 1
fi
echo "The app opened and stayed open for $seconds seconds."
