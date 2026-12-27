#!/usr/bin/env bash
# Downloads the two Maia-3 model files into $MAIA3_DIR (default
# ~/.cache/hindsight/maia3) for the Mind's golden tests and benchmark, and
# checks their SHA-256 (the same values rust/mind/src/tiers.rs accepts).
#
# The files are attached to this repository's "Important-files" release. The
# repository is private, so this uses the GitHub CLI and its token (GH_TOKEN
# in CI). The Light one is also put into assets/mind/, where the app bundles
# it; Settings › Coach brain downloads or imports the Full one. With
# MAIA3_LIGHT_ONLY=1 only the Light one is fetched, for an app build.
set -euo pipefail
DIR="${MAIA3_DIR:-$HOME/.cache/hindsight/maia3}"
TAG="${MAIA3_RELEASE:-Important-files}"
REPO="${GITHUB_REPOSITORY:-Shreyvats01/chess}"
FILES=(
  "maia3-5m.fp16.onnx ca22fc3031975932e693f9758149302efc177749165443ed52de828add8864fa"
  "maia3-23m.fp16.onnx c093e4c54ead1ca51a4a52135c0f21f64b8639a0469d128fea0d0cdeb6fac1c7"
)
[ -n "${MAIA3_LIGHT_ONLY:-}" ] && FILES=("${FILES[0]}")
mkdir -p "$DIR"
for entry in "${FILES[@]}"; do
  read -r name sha <<<"$entry"
  if [ -f "$DIR/$name" ] && [ "$(sha256sum "$DIR/$name" | cut -d' ' -f1)" = "$sha" ]; then
    echo "$name already present"
    continue
  fi
  rm -f "$DIR/$name"
  gh release download "$TAG" --repo "$REPO" --pattern "$name" --dir "$DIR"
  actual=$(sha256sum "$DIR/$name" | cut -d' ' -f1)
  if [ "$actual" != "$sha" ]; then
    echo "Checksum mismatch for $name: $actual" >&2
    rm -f "$DIR/$name"
    exit 1
  fi
  echo "OK: $DIR/$name"
done
ASSETS="$(cd "$(dirname "$0")/.." && pwd)/assets/mind"
mkdir -p "$ASSETS"
cp "$DIR/maia3-5m.fp16.onnx" "$ASSETS/"
echo "OK: $ASSETS/maia3-5m.fp16.onnx"
