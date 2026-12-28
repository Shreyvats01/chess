// C interface to an in-process Stockfish engine, used from Dart through FFI.
//
// Stockfish runs its normal UCI loop on a dedicated native thread. Its
// std::cin and std::cout are redirected into in-memory line queues, so the
// app talks to it with plain UCI text: sf_send() writes one command line and
// sf_read_line() returns one line of engine output.
//
// Stockfish is GPLv3; see stockfish/Copying.txt.

#ifndef STOCKFISH_BRIDGE_H_
#define STOCKFISH_BRIDGE_H_

#include <stdint.h>

#if defined(_WIN32)
#define SF_EXPORT __declspec(dllexport)
#else
#define SF_EXPORT __attribute__((visibility("default"))) __attribute__((used))
#endif

#ifdef __cplusplus
extern "C" {
#endif

// Starts the engine thread. Returns 0 when a new engine was started and 1 when
// one was already running.
SF_EXPORT int32_t sf_start(void);

// Queues one UCI command line for the engine. A trailing newline is optional.
SF_EXPORT void sf_send(const char* line);

// Copies the next line of engine output (without its newline) into buf, NUL
// terminated and truncated to cap - 1 bytes.
//
// Waits up to timeout_ms milliseconds; a negative value waits indefinitely.
// Returns the full length of the line, -1 on timeout, or -2 when the engine is
// not running and no output is left to read.
SF_EXPORT int32_t sf_read_line(char* buf, int32_t cap, int32_t timeout_ms);

// Returns 1 while the engine's UCI loop is running, otherwise 0.
SF_EXPORT int32_t sf_is_running(void);

#ifdef __cplusplus
}
#endif

#endif  // STOCKFISH_BRIDGE_H_
