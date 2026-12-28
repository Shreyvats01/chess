#!/usr/bin/env bash
# Formats the Dart and Rust code the way the checks expect it.
#
#   tool/format.sh           rewrite the files
#   tool/format.sh --check   change nothing; fail when a file is not formatted
#   tool/format.sh [--check] dart|rust    only one of them
set -euo pipefail
cd "$(dirname "$0")/.."
check=false only=all
for arg in "$@"; do
  case $arg in
    --check) check=true ;;
    dart | rust) only=$arg ;;
    *) sed -n '2,7s/^# \{0,1\}//p' "tool/$(basename "$0")"; exit 2 ;;
  esac
done

if [ "$only" != rust ]; then
  # Not the generated bindings, nor cargokit, which is a copy.
  git ls-files -z --cached --others --exclude-standard '*.dart' ':!:packages/coach_bridge/cargokit' ':!:packages/coach_bridge/lib/src/rust' |
    if $check; then xargs -0 dart format --output=none --set-exit-if-changed; else xargs -0 dart format; fi
fi
if [ "$only" != dart ]; then
  (cd rust && if $check; then cargo fmt --all --check > /dev/null; else cargo fmt --all; fi) ||
    { echo "Rust: not formatted. Run tool/format.sh"; exit 1; }
fi
