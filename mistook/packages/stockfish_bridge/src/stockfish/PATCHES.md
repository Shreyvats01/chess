# Local changes to Stockfish

This directory is Stockfish 19 (tag `sf_19`, commit in `VERSION`) with
`src/universal/`, `src/Makefile` and the network file removed, plus:

1. `src/shm.h`: POSIX shared memory for the network is skipped when `SF_NO_SHM`
   is defined. iOS builds define it, because the app sandbox has no use for
   sharing the network between processes. Stockfish already falls back to
   process-local memory when shared memory is unavailable, so behaviour is
   otherwise unchanged.

`src/main.cpp` is kept for reference but not compiled: `../stockfish_bridge.cpp`
replaces it.

Stockfish is free software under the GNU GPL v3 (`Copying.txt`).
