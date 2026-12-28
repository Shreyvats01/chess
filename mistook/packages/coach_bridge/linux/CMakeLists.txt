# Builds the Rust coach (../../../rust/coach_api) with Cargokit and bundles
# the shared library with the app.
cmake_minimum_required(VERSION 3.10)

set(PROJECT_NAME "coach_bridge")
project(${PROJECT_NAME} LANGUAGES CXX)

include("../cargokit/cmake/cargokit.cmake")
apply_cargokit(${PROJECT_NAME} ../../../rust/coach_api coach_api "")

set(coach_bridge_bundled_libraries
  "${${PROJECT_NAME}_cargokit_lib}"
  PARENT_SCOPE
)
