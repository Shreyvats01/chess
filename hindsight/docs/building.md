# Building and testing

The short way is `tool/setup.sh`, then `flutter run`. This page has the details. All commands run in `hindsight/`.

## What you need

- Flutter 3.50 or later (Dart 3.14). The checks use the version pinned in [`setup-hindsight`](../../.github/actions/setup-hindsight/action.yml).
- Rust 1.97 or later (stable, through [rustup](https://rustup.rs)). cargokit adds the Android and iOS targets it needs on the first build.
- For Android: the Android SDK with an NDK and CMake, and Java 21. The engine is C++.
- For iOS: Xcode and CocoaPods. The project is set up, but has not been tried on a phone yet.
- For Linux: `clang cmake ninja-build pkg-config libgtk-3-dev`, and `gstreamer1.0-plugins-good` for sound.
- Python 3, only for the data tools.

## The files that are not in git

`tool/setup.sh` fetches the first two. Each script checks what it downloads against a SHA-256 or builds it from public data.

| Script | What it gets | Without it |
| --- | --- | --- |
| `tool/fetch_nnue.sh` | Stockfish 19's network, 98 MB | The engine does not start: no reviews, no bots |
| `tool/fetch_maia3.sh` | The coach brain (Maia-3), 56 MB. The Light model goes into the app | No human-like opponents and no "at your level"; everything else works |
| `tool/fetch_puzzles.sh` | Lichess's puzzle export, 270 MB, and builds the bundled pack from it | The app has no puzzles until you import the library in *Settings › Puzzle library* |

## Running it

```sh
flutter run                 # a connected phone or an emulator
flutter run -d linux        # on the desktop, the quickest way to try a change
flutter build apk --release --split-per-abi
```

Two environment variables stand in for phone features on the desktop:

- `HINDSIGHT_OPEN_PGN=/path/game.pgn` opens a file at launch, like "Open with".
- `HINDSIGHT_TEXT_SCALE=1.6` simulates a large system text size.

Chess.com asks API clients for a contact address in their User-Agent. The app sends `Hindsight/1.0 (chess game review app)`. To add an address to your own build: `flutter build apk --dart-define=CONTACT_EMAIL=you@example.com`.

## Changing the Rust API

After a change in `rust/coach_api/src/api/`, regenerate the bindings and commit them:

```sh
cargo install flutter_rust_bridge_codegen --version 2.13.0
cd packages/coach_bridge && flutter_rust_bridge_codegen generate
```

## Tests

`tool/check.sh` runs what a pull request has to pass, `tool/check.sh --quick` only the app's part of it. One at a time:

```sh
flutter analyze && flutter test                              # the app
(cd packages/review_core && dart test)                       # scoring, motifs, training moments
(cd rust && cargo clippy --workspace --all-targets -- -D warnings && cargo test --workspace)
(cd rust && cargo build -p coach_api) && (cd packages/coach_bridge && flutter test)   # the bridge
```

The engine, memory and speed budgets and the simulated learners take longer; the checks on GitHub run them for you. How to run them yourself: [Testing](coach-architecture.md#testing) in the architecture, and the head of each test file.

One test compares the port of Lichess's `Divider` with Lichess's own split on 50 games. It is skipped until its fixture exists:

```sh
python3 packages/review_core/tool/fetch_lichess_divisions.py --user <lichess-user> --max 60
```

## When something goes wrong

- **"Host not found" or 404 while fetching:** run the script again; finished files are kept.
- **The Rust part does not build for Android:** `rustup update stable`, then `flutter clean`.
- **The engine reports a missing network:** `tool/fetch_nnue.sh`, then a full restart (not a hot reload).
- **Anything else:** open an issue with the output of `flutter doctor -v`.
