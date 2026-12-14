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
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
OUT="$ROOT/assets/puzzles/core.sqlite"
URL="https://database.lichess.org/lichess_db_puzzle.csv.zst"
CACHE="${XDG_CACHE_HOME:-$HOME/.cache}/hindsight"
mkdir -p "$(dirname "$OUT")" "$CACHE"

if [ -f "$OUT" ] && [ -z "${FORCE:-}" ]; then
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

echo "Building the core pack from $CSV"
cargo run --quiet --release --manifest-path "$ROOT/rust/Cargo.toml" -p coach_tools -- \
  build-core "$CSV" "$OUT.part" --source "$(basename "$CSV")"
mv "$OUT.part" "$OUT"
# The app copies the pack out of its bundle when this stamp changes.
printf '{"sha256":"%s","bytes":%s}\n' "$(sha256sum "$OUT" | cut -d' ' -f1)" "$(wc -c < "$OUT" | tr -d ' ')" \
  > "$(dirname "$OUT")/core.json"
cargo run --quiet --release --manifest-path "$ROOT/rust/Cargo.toml" -p coach_tools -- \
  inspect "$OUT" --sample 1
echo "OK: $OUT"
