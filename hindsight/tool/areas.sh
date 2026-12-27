#!/usr/bin/env bash
# Which checks a change needs. The checks on GitHub ask this script, so this
# is the one place to edit when a folder is added or a test starts to read
# something new.
#
#   git diff --name-only main | tool/areas.sh   the areas those files belong to
#   tool/areas.sh --keys                        a fingerprint of each area's
#                                               files, as committed
#
# app          screens, words, review logic: analysis, app and review tests
# coach        the Rust coach and its bridge: lints and tests
# engine       Stockfish, the Mind, memory: engine tests, memory, speed
# simulations  how the coach decides: simulated learners
# apk          what only a build for phones can break: a test APK
set -euo pipefail
all="app coach engine simulations apk"

# areas_of PATH sets $areas. The first line that fits decides.
areas_of() {
  case $1 in
    # How the checks themselves work.
    .github/actions/* | .github/workflows/android-ci.yml | hindsight/tool/areas.sh) areas=$all ;;
    # Outside the app, documents, and what no check looks at.
    *.md | [!h]* | hindsight/docs/*) areas= ;;
    hindsight/ios/* | hindsight/linux/* | hindsight/packages/*/ios/* | hindsight/packages/*/linux/*) areas= ;;
    hindsight/ml/* | hindsight/tool/*.py | hindsight/tool/*.txt | hindsight/tool/setup.sh | hindsight/tool/check.sh | hindsight/tool/smoke_test.sh | hindsight/tool/background_test.sh) areas= ;;
    */.gitignore | hindsight/.metadata | */LICENSE) areas= ;;

    # The app. The engine checks the lessons and openings it teaches, and
    # runs with the code that shares out the phone's memory.
    hindsight/lib/engine/* | hindsight/lib/memory/* | hindsight/lib/ml/*) areas="app engine" ;;
    hindsight/lib/coach/strategy.dart | hindsight/lib/coach/chosen_lines.dart | hindsight/lib/coach/coach_service.dart) areas="app engine" ;;
    hindsight/assets/lessons/* | hindsight/assets/openings/* | hindsight/assets/config/*) areas="app engine" ;;
    hindsight/test/memory/soak_test.dart | hindsight/test/coach/strategy_test.dart | hindsight/test/coach/chosen_lines_test.dart) areas="app engine" ;;
    hindsight/assets/nnue/* | hindsight/assets/mind/* | hindsight/assets/puzzles/*) areas="app apk" ;;
    hindsight/lib/* | hindsight/test/* | hindsight/assets/* | hindsight/analysis_options.yaml) areas=app ;;
    hindsight/pubspec.*) areas="app engine apk" ;;
    hindsight/android/*) areas=apk ;;

    # The packages.
    hindsight/packages/review_core/*) areas=app ;;
    hindsight/packages/stockfish_bridge/lib/* | hindsight/packages/stockfish_bridge/test/*) areas="app engine" ;;
    hindsight/packages/stockfish_bridge/src/* | hindsight/packages/stockfish_bridge/android/*) areas="engine apk" ;;
    hindsight/packages/stockfish_bridge/*) areas="app engine apk" ;;
    hindsight/packages/coach_bridge/cargokit/* | hindsight/packages/coach_bridge/android/*) areas=apk ;;
    hindsight/packages/coach_bridge/lib/* | hindsight/packages/coach_bridge/test/*) areas="app coach" ;;
    hindsight/packages/coach_bridge/*) areas="app coach apk" ;;

    # The Rust coach. An app test reads the game facts too.
    hindsight/rust/coach_core/tests/fixtures/game_facts.json) areas="app coach" ;;
    hindsight/rust/*/tests/* | hindsight/rust/rustfmt.toml) areas=coach ;;
    hindsight/rust/Cargo.* | hindsight/rust/*/Cargo.toml) areas="coach engine simulations apk" ;;
    hindsight/rust/mind/*) areas="coach engine" ;;
    hindsight/rust/coach_api/*) areas="coach engine apk" ;;
    hindsight/rust/coach_core/src/pack.rs | hindsight/rust/coach_core/src/builder.rs | hindsight/rust/coach_core/src/chess.rs) areas="coach engine simulations" ;;
    hindsight/rust/coach_core/src/themes.rs | hindsight/rust/coach_core/src/synth.rs | hindsight/rust/coach_tools/src/main.rs) areas="coach engine simulations" ;;
    hindsight/rust/coach_tools/src/mind_tools.rs) areas="coach engine" ;;
    hindsight/rust/coach_core/* | hindsight/rust/coach_tools/*) areas="coach simulations" ;;

    # The tools the checks use.
    hindsight/tool/format.sh) areas="app coach" ;;
    hindsight/tool/check_apk.sh) areas=apk ;;
    hindsight/tool/fetch_maia3.sh | hindsight/tool/fetch_nnue.sh) areas="coach engine apk" ;;
    hindsight/tool/fetch_puzzles.sh) areas=apk ;;

    # Not on the list yet: better too much than too little.
    *) areas=$all ;;
  esac
}

if [ "${1:-}" = --keys ]; then
  cd "$(git rev-parse --show-toplevel)"
  files=$(git ls-tree -r HEAD | while read -r mode _ hash path; do
    areas_of "$path"
    for area in $areas; do echo "$area $mode $hash $path"; done
  done)
  for area in $all; do echo "$area=$(grep "^$area " <<< "$files" | git hash-object --stdin)"; done
else
  found=" "
  while read -r path; do
    areas_of "$path"
    for area in $areas; do case $found in *" $area "*) ;; *) found+="$area " ;; esac; done
  done
  for area in $all; do case $found in *" $area "*) echo "$area" ;; esac; done
fi
