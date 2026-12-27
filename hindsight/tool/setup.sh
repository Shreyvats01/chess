#!/usr/bin/env bash
# Gets a fresh clone ready to run: looks for the tools, fetches what is not
# in git and the Dart packages. Safe to run again; finished parts are kept.
#
#   tool/setup.sh             what the app needs to run (about 150 MB)
#   tool/setup.sh --puzzles   also the bundled puzzles (270 MB more)
set -euo pipefail
cd "$(dirname "$0")/.."
puzzles=false
case "${1:-}" in
  '') ;;
  --puzzles) puzzles=true ;;
  *) sed -n '2,6s/^# \{0,1\}//p' "tool/$(basename "$0")"; exit 2 ;;
esac

# need NAME COMMAND LEAST HOW: is the tool there, and new enough?
missing=0
need() {
  local found
  found=$($2 2> /dev/null | grep -oE '[0-9]+\.[0-9]+(\.[0-9]+)?' | head -1 || true)
  if [ -z "$found" ]; then
    echo "✗ $1 is missing. $4"; missing=1
  elif [ "$(printf '%s\n%s\n' "$3" "$found" | sort -V | head -1)" != "$3" ]; then
    echo "✗ $1 $found is too old, $3 or later is needed. $4"; missing=1
  else
    echo "✓ $1 $found"
  fi
}
need Flutter "flutter --version" 3.50 "https://docs.flutter.dev/get-started/install"
need Rust "rustc --version" 1.97 "https://rustup.rs, or: rustup update stable"
need curl "curl --version" 7.0 "Install it with your system's package manager."
if ! command -v rustup > /dev/null; then echo "✗ rustup is missing. Builds for phones add their targets with it: https://rustup.rs"; missing=1; fi
[ "$missing" = 0 ] || { echo; echo "Install what is missing, then run this again."; exit 1; }
if [ -z "${ANDROID_HOME:-${ANDROID_SDK_ROOT:-}}" ]; then
  echo "· No ANDROID_HOME. For an Android phone, let 'flutter doctor' find the SDK. The desktop needs none."
fi

echo; echo "The engine's network"
tool/fetch_nnue.sh
echo; echo "The coach brain"
MAIA3_LIGHT_ONLY=1 tool/fetch_maia3.sh
if $puzzles; then echo; echo "The puzzles"; tool/fetch_puzzles.sh; fi

echo; echo "Dart packages"
flutter pub get
(cd packages/review_core && dart pub get)
(cd packages/coach_bridge && flutter pub get)

echo
echo "Ready. Next: flutter run"
if [ ! -f assets/puzzles/core.sqlite ]; then
  echo "No puzzles are bundled: tool/setup.sh --puzzles, or import them in the app under Settings › Puzzle library."
fi
