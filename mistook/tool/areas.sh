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
    .github/actions/* | .github/workflows/android-ci.yml | mistook/tool/areas.sh) areas=$all ;;
    # Outside the app, documents, and what no check looks at.
    *.md | [!m]* | mistook/docs/*) areas= ;;
    mistook/ios/* | mistook/linux/* | mistook/packages/*/ios/* | mistook/packages/*/linux/*) areas= ;;
    mistook/ml/* | mistook/tool/*.py | mistook/tool/*.txt | mistook/tool/setup.sh | mistook/tool/check.sh | mistook/tool/smoke_test.sh | mistook/tool/background_test.sh) areas= ;;
    */.gitignore | mistook/.metadata | */LICENSE) areas= ;;

    # The app. The engine checks the lessons and openings it teaches, and
    # runs with the code that shares out the phone's memory.
    mistook/lib/engine/* | mistook/lib/memory/* | mistook/lib/ml/*) areas="app engine" ;;
    mistook/lib/coach/strategy.dart | mistook/lib/coach/chosen_lines.dart | mistook/lib/coach/coach_service.dart) areas="app engine" ;;
    mistook/assets/lessons/* | mistook/assets/openings/* | mistook/assets/config/*) areas="app engine" ;;
    mistook/test/memory/soak_test.dart | mistook/test/coach/strategy_test.dart | mistook/test/coach/chosen_lines_test.dart) areas="app engine" ;;
    mistook/assets/nnue/* | mistook/assets/mind/* | mistook/assets/puzzles/*) areas="app apk" ;;
    mistook/lib/* | mistook/test/* | mistook/assets/* | mistook/analysis_options.yaml) areas=app ;;
    mistook/pubspec.*) areas="app engine apk" ;;
    mistook/android/*) areas=apk ;;

    # The packages.
    mistook/packages/review_core/*) areas=app ;;
    mistook/packages/stockfish_bridge/lib/* | mistook/packages/stockfish_bridge/test/*) areas="app engine" ;;
    mistook/packages/stockfish_bridge/src/* | mistook/packages/stockfish_bridge/android/*) areas="engine apk" ;;
    mistook/packages/stockfish_bridge/*) areas="app engine apk" ;;
    mistook/packages/coach_bridge/cargokit/* | mistook/packages/coach_bridge/android/*) areas=apk ;;
    mistook/packages/coach_bridge/lib/* | mistook/packages/coach_bridge/test/*) areas="app coach" ;;
    mistook/packages/coach_bridge/*) areas="app coach apk" ;;

    # The Rust coach. An app test reads the game facts too.
    mistook/rust/coach_core/tests/fixtures/game_facts.json) areas="app coach" ;;
    mistook/rust/*/tests/* | mistook/rust/rustfmt.toml) areas=coach ;;
    mistook/rust/Cargo.* | mistook/rust/*/Cargo.toml) areas="coach engine simulations apk" ;;
    mistook/rust/mind/*) areas="coach engine" ;;
    mistook/rust/coach_api/*) areas="coach engine apk" ;;
    mistook/rust/coach_core/src/pack.rs | mistook/rust/coach_core/src/builder.rs | mistook/rust/coach_core/src/chess.rs) areas="coach engine simulations" ;;
    mistook/rust/coach_core/src/themes.rs | mistook/rust/coach_core/src/synth.rs | mistook/rust/coach_tools/src/main.rs) areas="coach engine simulations" ;;
    mistook/rust/coach_tools/src/mind_tools.rs) areas="coach engine" ;;
    mistook/rust/coach_core/* | mistook/rust/coach_tools/*) areas="coach simulations" ;;

    # The tools the checks use.
    mistook/tool/format.sh) areas="app coach" ;;
    mistook/tool/check_apk.sh) areas=apk ;;
    mistook/tool/fetch_maia3.sh | mistook/tool/fetch_nnue.sh) areas="coach engine apk" ;;
    mistook/tool/fetch_puzzles.sh) areas=apk ;;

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
