#!/usr/bin/env bash
# Runs what a pull request has to pass, and says at the end what failed. The
# checks on GitHub do the parts your change touches (tool/areas.sh), and where
# it matters the engine, the budgets, the simulated learners and an APK.
#
#   tool/check.sh            the app and the Rust coach
#   tool/check.sh --quick    only the app: enough while you work on it
set -uo pipefail
cd "$(dirname "$0")/.." || exit 1
quick=false
case "${1:-}" in
  '') ;;
  --quick) quick=true ;;
  *) sed -n '2,7s/^# \{0,1\}//p' "tool/$(basename "$0")"; exit 2 ;;
esac

results=()
failed=0
step() {
  local title="$1" start=$SECONDS; shift
  printf '\n── %s\n' "$title"
  if "$@"; then results+=("✓ $title, $((SECONDS - start)) s"); else results+=("✗ $title"); failed=1; fi
}
# shellcheck disable=SC2329  # step calls them by name
in_folder() { (cd "$1" && shift && "$@"); }
# shellcheck disable=SC2329
bridge() { in_folder rust cargo build --locked -p coach_api && in_folder packages/coach_bridge flutter test; }

which=dart; $quick || which=
step "Formatting" tool/format.sh --check $which
step "Analysis" flutter analyze
step "App tests" flutter test
step "Review tests" in_folder packages/review_core dart test
if ! $quick; then
  step "Rust lints" in_folder rust cargo clippy --workspace --all-targets --locked -- -D warnings
  step "Rust tests" in_folder rust cargo test --workspace --locked
  step "Bridge tests" bridge
fi

printf '\n'
printf '%s\n' "${results[@]}"
exit "$failed"
