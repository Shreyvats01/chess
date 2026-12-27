#!/usr/bin/env bash
# Goes through the setup of the app that smoke_test.sh installed, as a player
# would, and checks on Android itself that work goes on in the background:
# the downloads and the analysis of the first games carry on with the app out
# of sight, and the notification panel says how far they are. Leaves
# pictures of the panel in the folder given.
#
#   tool/background_test.sh [output-folder] [Lichess account to fetch]
set -euo pipefail
out="${1:-.}" player="${2:-maia1}"
package=dev.hindsight.hindsight
mkdir -p "$out"

fail() {
  echo "::error title=Background work::$1"
  adb exec-out screencap -p > "$out/background-failed.png" || true
  adb shell dumpsys notification --noredact > "$out/notifications.txt" || true
  adb logcat -d > "$out/background-logcat.txt" || true
  grep -E "FATAL|AndroidRuntime|flutter|ForegroundService" "$out/background-logcat.txt" | tail -40 || true
  cat "$out/window.xml" 2> /dev/null | grep -oE '(text|content-desc)="[^"]+"' | head -40 || true
  echo "Notices: $(notices | paste -sd'|')"
  adb shell dumpsys activity services "$package" | grep -E "ServiceRecord|isForeground" || true
  exit 1
}

# at TEXT [AFTER] prints the middle of what says TEXT on the screen, if
# anything does; with AFTER, of the first one that follows what says AFTER.
at() {
  adb shell uiautomator dump /sdcard/window.xml > /dev/null 2>&1 || return 1
  adb exec-out cat /sdcard/window.xml > "$out/window.xml"
  python3 -I - "$out/window.xml" "$1" "${2:-}" << 'PY'
import re, sys, xml.etree.ElementTree as tree
found = None
wanted, after = sys.argv[2].lower(), sys.argv[3].lower()
for n in tree.parse(sys.argv[1]).iter("node"):
    # Android writes some of its buttons in capitals.
    said = [n.get(k, "").lower() for k in ("text", "content-desc", "class")]
    if after:
        after = "" if any(s.startswith(after) for s in said) else after
        continue
    # What says exactly this comes before what begins with it.
    exact = wanted in said
    if exact or (found is None and any(s.startswith(wanted) for s in said)):
        found = [int(x) for x in re.findall(r"\d+", n.get("bounds"))]
        if exact:
            break
if not found:
    sys.exit(1)
a, b, c, d = found
print((a + c) // 2, (b + d) // 2)
PY
}

# tap TEXT [seconds] [AFTER]: waits for it, then taps it.
tap() {
  local where end=$((SECONDS + ${2:-30}))
  while [ "$SECONDS" -lt "$end" ]; do
    if where=$(at "$1" "${3:-}"); then
      # shellcheck disable=SC2086 # Two numbers.
      adb shell input tap $where
      echo "Tapped \"$1\""
      sleep 1
      return
    fi
    sleep 1
  done
  return 1
}

# What the app's notices say: a title or text on each line.
notices() {
  adb shell dumpsys notification --noredact | tr -d '\r' |
    awk -v p="pkg=$package" '/NotificationRecord\(/ { mine = index($0, p) } mine' |
    sed -nE 's/^ *android\.(title|text)=[A-Za-z.]* \((.*)\)$/\2/p' | awk '!seen[$0]++'
}

# wait_for PATTERN SECONDS: until a notice says it.
wait_for() {
  local end=$((SECONDS + $2)) said
  while [ "$SECONDS" -lt "$end" ]; do
    said=$(notices)
    if grep -qE "$1" <<< "$said"; then
      grep -m1 -E "$1" <<< "$said"
      return
    fi
    sleep 1
  done
  return 1
}

panel() {
  adb shell cmd statusbar expand-notifications
  sleep 2
  adb exec-out screencap -p > "$out/$1.png"
}

echo "== Setup: the downloads"
tap "Get started" 60 || fail "the setup did not open"
for _ in level goal; do
  tap "Continue" || fail "the setup did not go on"
done
adb exec-out screencap -p > "$out/setup.png"
tap "Download and continue" || fail "the setup does not offer the downloads"
tap "Allow" || fail "nothing asked to show notifications"
wait_for "^(Downloading|Building)" 30 || fail "no notice about the downloads"

echo "== The app out of sight"
adb shell input keyevent KEYCODE_HOME
sleep 3
grep -q "isForeground=true" <<< "$(adb shell dumpsys activity services "$package")" || fail "nothing keeps the app at work"
first=$(notices)
end=$((SECONDS + 60))
while [ "$(notices)" = "$first" ]; do
  [ "$SECONDS" -lt "$end" ] || fail "the notice stands still: $first"
  sleep 2
done
echo "From: ${first//$'\n'/ | }"
echo "To:   $(notices | paste -sd'|' | sed 's/|/ | /g')"
notice=$(grep -oE "^(Downloading|Building) the" <<< "$(notices)") || fail "the notice is gone"
notice=${notice%%$'\n'*}
panel panel-downloads

echo "== The notice's button"
if ! tap "Stop" 10; then
  # Folded, a notice shows no buttons.
  tap "Expand" 5 "$notice" || true
  tap "Stop" 10 || fail "the notice has no button"
fi
end=$((SECONDS + 20))
while grep -qE "^(Downloading|Building)" <<< "$(notices)"; do
  [ "$SECONDS" -lt "$end" ] || fail "the button did not stop the download"
  sleep 1
done
adb shell cmd statusbar collapse

echo "== The first games"
adb shell am start -W -n "$package/.MainActivity" > /dev/null
tap "From Lichess" || fail "the setup lost its place"
tap "android.widget.EditText" || fail "no field for the username"
sleep 1
adb shell input text "$player"
adb shell input keyevent KEYCODE_ENTER
if ! wait_for "of [0-9]+ (games )?analysed" 60; then
  at "x" || true
  if grep -qE "Could not load|Lichess returned|busy" "$out/window.xml"; then
    echo "::warning title=Background work::Lichess did not answer, so the analysis was not tried"
    exit 0
  fi
  fail "the first games are not analysed on their own"
fi
adb shell input keyevent KEYCODE_HOME
wait_for "^[1-9][0-9]* of [0-9]+ (games )?analysed" 180 || fail "no game was analysed out of sight"
panel panel-games
# Seen at a glance, without unfolding the notice.
end=$((SECONDS + 30))
while true; do
  at "x" > /dev/null || true
  if grep -oE "[0-9]+ of [0-9]+ games analysed" "$out/window.xml"; then break; fi
  [ "$SECONDS" -lt "$end" ] || fail "the panel does not show how many games are analysed"
  sleep 1
done
adb shell cmd statusbar collapse

adb logcat -d > "$out/background-logcat.txt"
if grep -E "FATAL EXCEPTION|E/flutter|E flutter|ANR in $package" "$out/background-logcat.txt"; then fail "the app reported errors"; fi
echo "Downloads and the analysis go on in the background, and the panel says how far they are."
