#!/usr/bin/env bash
# Checks that built APKs hold everything the app cannot do without: the
# engine and its network, the coach and its model, the puzzle pack with its
# stamp, and the content of the lessons. The app starts without some of
# these and quietly offers less, so a build has to notice.
#
#   tool/check_apk.sh app.apk...
set -euo pipefail
failed=0
for apk in "$@"; do
  files=$(unzip -Z1 "$apk")
  missing=()
  a=assets/flutter_assets/assets
  for pattern in "$a/nnue/.*\.nnue" "$a/mind/maia3-5m\.fp16\.onnx" "$a/puzzles/core\.sqlite" "$a/puzzles/core\.json" \
    "$a/book/book\.sqlite" "$a/lessons/strategy\.json" "$a/openings/systems\.json" "$a/config/review_config\.json"; do
    grep -qx "$pattern" <<< "$files" || missing+=("$pattern")
  done
  abis=$(sed -nE 's#^lib/([^/]+)/libapp\.so$#\1#p' <<< "$files")
  [ -n "$abis" ] || missing+=("lib/*/libapp.so")
  for abi in $abis; do
    for lib in libflutter libstockfish_bridge libcoach_api; do
      grep -qx "lib/$abi/$lib\.so" <<< "$files" || missing+=("lib/$abi/$lib.so")
    done
  done
  if [ ${#missing[@]} -gt 0 ]; then
    failed=1
    echo "::error title=$(basename "$apk") is incomplete::missing ${missing[*]}"
  else
    echo "$(basename "$apk"): complete, $(du -m "$apk" | cut -f1) MB, $(paste -sd' ' <<< "$abis")"
  fi
done
exit "$failed"
