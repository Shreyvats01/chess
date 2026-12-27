#!/usr/bin/env bash
# Downloads the NNUE network Stockfish 19 was released with into
# assets/nnue/, where the app bundles it. The file is ~98 MB and is not
# committed to git.
set -euo pipefail
# Older versions of macOS only have shasum.
command -v sha256sum > /dev/null || sha256sum() { shasum -a 256 "$@"; }
NET=nn-1a298aa575a0.nnue
SHA256=1a298aa575a085434d29027978dc36867fe9c5bcea9376654b7a8eba1e52dfc2
DIR="$(cd "$(dirname "$0")/.." && pwd)/assets/nnue"
mkdir -p "$DIR"
if [ -f "$DIR/$NET" ]; then echo "$NET already present"; exit 0; fi
for url in \
  "https://tests.stockfishchess.org/api/nn/$NET" \
  "https://github.com/official-stockfish/networks/raw/master/$NET"; do
  echo "Fetching $url"
  if curl -fL --retry 3 -o "$DIR/$NET.part" "$url"; then
    mv "$DIR/$NET.part" "$DIR/$NET"
    break
  fi
done
[ -f "$DIR/$NET" ] || { echo "Download failed" >&2; exit 1; }
actual=$(sha256sum "$DIR/$NET" | cut -d' ' -f1)
[ "$actual" = "$SHA256" ] || { echo "Checksum mismatch: $actual" >&2; rm -f "$DIR/$NET"; exit 1; }
echo "OK: $DIR/$NET"
