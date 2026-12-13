# Builds Stockfish 19 plus the UCI bridge as one shared library.
# Used by Android (externalNativeBuild) and Linux (desktop/dev builds).
# iOS compiles the same sources through ios/stockfish_bridge.podspec.

cmake_minimum_required(VERSION 3.10)
project(stockfish_bridge_library VERSION 19.0 LANGUAGES CXX)

set(CMAKE_CXX_STANDARD 17)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(CMAKE_CXX_EXTENSIONS OFF)

set(SF_DIR "${CMAKE_CURRENT_SOURCE_DIR}/stockfish/src")
file(GLOB_RECURSE SF_SOURCES "${SF_DIR}/*.cpp")
# The bridge replaces Stockfish's main().
list(FILTER SF_SOURCES EXCLUDE REGEX ".*/main\\.cpp$")

add_library(stockfish_bridge SHARED
  "stockfish_bridge.cpp"
  ${SF_SOURCES}
)

set_target_properties(stockfish_bridge PROPERTIES
  PUBLIC_HEADER stockfish_bridge.h
  OUTPUT_NAME "stockfish_bridge"
  CXX_VISIBILITY_PRESET hidden
  VISIBILITY_INLINES_HIDDEN ON
)

# The network is loaded at runtime with `setoption name EvalFile`, so the
# library does not embed the ~98 MB .nnue file.
target_compile_definitions(stockfish_bridge PRIVATE
  DART_SHARED_LIB
  NDEBUG
  NNUE_EMBEDDING_OFF
)

if(NOT MSVC)
  target_compile_options(stockfish_bridge PRIVATE -O3 -fno-exceptions -Wno-unused-parameter)
endif()

# Per-architecture SIMD settings, mirroring Stockfish's Makefile:
#   arm64-v8a   -> ARCH=armv8
#   armeabi-v7a -> ARCH=armv7-neon
#   x86_64      -> ARCH=x86-64-sse41-popcnt
if(ANDROID)
  set(SF_TARGET "${ANDROID_ABI}")
else()
  string(TOLOWER "${CMAKE_SYSTEM_PROCESSOR}" SF_TARGET)
endif()

if(SF_TARGET MATCHES "arm64-v8a|aarch64|arm64")
  target_compile_definitions(stockfish_bridge PRIVATE IS_64BIT USE_POPCNT USE_NEON=8)
elseif(SF_TARGET MATCHES "armeabi-v7a|armv7")
  target_compile_definitions(stockfish_bridge PRIVATE USE_POPCNT USE_NEON=7)
  target_compile_options(stockfish_bridge PRIVATE -mfpu=neon)
elseif(SF_TARGET MATCHES "x86_64|amd64")
  target_compile_definitions(stockfish_bridge PRIVATE
    IS_64BIT USE_POPCNT USE_SSE2 USE_SSSE3 USE_SSE41)
  target_compile_options(stockfish_bridge PRIVATE -msse4.1 -mssse3 -mpopcnt)
endif()

find_package(Threads REQUIRED)
target_link_libraries(stockfish_bridge PRIVATE Threads::Threads)

if(ANDROID)
  if(ANDROID_ABI STREQUAL "armeabi-v7a")
    target_link_libraries(stockfish_bridge PRIVATE atomic)
  endif()
  # Support Android 15+ devices with 16 KB pages.
  target_link_options(stockfish_bridge PRIVATE "-Wl,-z,max-page-size=16384")
endif()
