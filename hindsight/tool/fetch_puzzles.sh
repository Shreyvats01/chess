#!/usr/bin/env bash
# Builds the bundled puzzle pack, assets/puzzles/core.sqlite, from the
# Lichess puzzle database (CC0, https://database.lichess.org/#puzzles).
#
# The pack is ~15 MB, rebuilt from the monthly export and not committed.
# CI runs this before building the app and caches the result. Without the
# pack the app still runs; Settings › Puzzle library downloads and imports
# the database on the device instead.
#
#   tool/fetch_puzzles.sh                 download the export, then build
#   PUZZLE_CSV=path tool/fetch_puzzles.sh build from a file you already have
#   FORCE=1 tool/fetch_puzzles.sh         rebuild even if the pack exists
set -euo pipefail
# Older versions of macOS only have shasum.
command -v sha256sum > /dev/null || sha256sum() { shasum -a 256 "$@"; }
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
OUT="$ROOT/assets/puzzles/core.sqlite"
URL="https://database.lichess.org/lichess_db_puzzle.csv.zst"
CACHE="${XDG_CACHE_HOME:-$HOME/.cache}/hindsight"
mkdir -p "$(dirname "$OUT")" "$CACHE"

# The app copies the pack out of its bundle when this stamp changes. Without
# it, the app takes its build to have no pack.
stamp() {
  printf '{"sha256":"%s","bytes":%s}\n' "$(sha256sum "$OUT" | cut -d' ' -f1)" "$(wc -c < "$OUT" | tr -d ' ')" \
    > "$(dirname "$OUT")/core.json"
}

if [ -f "$OUT" ] && [ -z "${FORCE:-}" ]; then
  [ -f "$(dirname "$OUT")/core.json" ] || stamp
  echo "$(basename "$OUT") already present (FORCE=1 rebuilds it)"
  exit 0
fi

CSV="${PUZZLE_CSV:-}"
if [ -z "$CSV" ]; then
  CSV="$CACHE/lichess_db_puzzle.csv.zst"
  if [ ! -f "$CSV" ]; then
    echo "Fetching $URL (~270 MB)"
    curl -fL --retry 3 -o "$CSV.part" "$URL"
    mv "$CSV.part" "$CSV"
  fi
fi
[ -f "$CSV" ] || { echo "No puzzle export at $CSV" >&2; exit 1; }

build() {
  echo "Building the core pack from $1"
  cargo run --quiet --release --manifest-path "$ROOT/rust/Cargo.toml" -p coach_tools -- \
    build-core "$1" "$OUT.part" --source "$(basename "$CSV")"
}
if ! build "$CSV"; then
  # Tell a damaged download from a fault in the built-in zstd reader (the
  # one the app uses for on-device imports): check the file with the zstd
  # tool and, if it is sound, build from its output instead.
  case "$CSV" in *.zst) ;; *) exit 1 ;; esac
  command -v zstd > /dev/null || exit 1
  if ! zstd -tq "$CSV"; then
    if [ -z "${PUZZLE_CSV:-}" ]; then
      echo "The download is damaged; removing it so the next run fetches it again" >&2
      rm -f "$CSV"
    else
      echo "$CSV is damaged" >&2
    fi
    exit 1
  fi
  echo "::warning::The built-in zstd reader failed on a sound $(basename "$CSV"); building from the zstd tool's output"
  PLAIN="$CACHE/lichess_db_puzzle.csv"
  zstd -dqf "$CSV" -o "$PLAIN"
  trap 'rm -f "$PLAIN"' EXIT
  build "$PLAIN"
fi
mv "$OUT.part" "$OUT"
stamp
cargo run --quiet --release --manifest-path "$ROOT/rust/Cargo.toml" -p coach_tools -- \
  inspect "$OUT" --sample 1
echo "OK: $OUT"
