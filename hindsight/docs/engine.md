# Stockfish in the app

`packages/stockfish_bridge` vendors the Stockfish 19 source (`src/stockfish`, with one small patch listed in `PATCHES.md`) and compiles it into the app:

- **Android:** the plugin's Gradle file builds `src/CMakeLists.txt` with the NDK for arm64-v8a, armeabi-v7a and x86_64.
- **iOS:** the podspec compiles the same sources for arm64 and the simulators.
- **Linux:** `linux/CMakeLists.txt`, for development.

How it runs:

- The engine runs in-process, on its own native thread. `stockfish_bridge.cpp` redirects its UCI input and output to in-memory queues and exposes them over C.
- Dart drives it from a background isolate (`StockfishEngine`), so analysis never blocks the UI.
- The NNUE network is an app asset. On first launch it is copied to app storage, then passed with `setoption name EvalFile`.
- Threads and hash come from Advanced Settings.
- Analysis pauses while the app is in the background.

To update Stockfish:

1. Replace `src/stockfish` and reapply `PATCHES.md`.
2. Update the network name and SHA-256 in `tool/fetch_nnue.sh` and `lib/engine/engine_host.dart`.
3. Change the `sf19` prefix of `AppSettings.engineKey` so cached reviews are marked stale.

What Stockfish's licence asks of anyone who distributes the app: [THIRD_PARTY_NOTICES.md](../../THIRD_PARTY_NOTICES.md).
