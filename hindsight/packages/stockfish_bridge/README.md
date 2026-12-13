# stockfish_bridge

Stockfish 19 compiled into the app and spoken to over UCI from a background
isolate. Used by Hindsight; not published.

* `src/stockfish/` – vendored Stockfish 19 source (GPLv3, see `PATCHES.md`).
* `src/stockfish_bridge.cpp` – runs Stockfish's UCI loop on a native thread with
  `std::cin`/`std::cout` redirected to in-memory line queues, and exposes
  `sf_start`, `sf_send`, `sf_read_line` and `sf_is_running` over C.
* `src/CMakeLists.txt` – Android (arm64-v8a, armeabi-v7a, x86_64) and Linux.
* `ios/stockfish_bridge.podspec` – iOS arm64 (and x86_64 simulators).
* `lib/src/engine.dart` – `StockfishEngine`: a worker isolate that queues
  searches, parses `info` lines and returns `SearchResult`s.

The network is not embedded. The app ships `nn-1a298aa575a0.nnue` as an asset,
copies it to app storage on first launch and passes the path with
`EngineOptions.evalFile` (`setoption name EvalFile`).

## Host test

```sh
cmake -S src -B build/host -DCMAKE_BUILD_TYPE=Release
cmake --build build/host -j
STOCKFISH_BRIDGE_LIBRARY=$PWD/build/host/libstockfish_bridge.so \
STOCKFISH_NNUE=/path/to/nn-1a298aa575a0.nnue flutter test
```
