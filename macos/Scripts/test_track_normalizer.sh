#!/usr/bin/env bash
set -euo pipefail

PROJECT_DIR="$(pwd)/macos"
BUILD_DIR="$PROJECT_DIR/build/tests"
mkdir -p "$BUILD_DIR"

compile_test() {
  local output="$1"
  shift
  clang++ \
    -std=c++20 \
    -Wall -Wextra -pedantic \
    -I "$PROJECT_DIR/src/Core" \
    "$@" \
    -o "$BUILD_DIR/$output"
}

compile_test DiscogsCreditDataTests \
  "$PROJECT_DIR/src/Core/DiscogsCreditData.cpp" \
  "$PROJECT_DIR/Tests/DiscogsCreditDataTests.cpp"

compile_test DiscogsTrackNormalizerTests \
  "$PROJECT_DIR/src/Core/DiscogsTrackNormalizer.cpp" \
  "$PROJECT_DIR/Tests/DiscogsTrackNormalizerTests.cpp"

compile_test DiscogsTrackMatcherTests \
  "$PROJECT_DIR/src/Core/DiscogsTrackNormalizer.cpp" \
  "$PROJECT_DIR/src/Core/DiscogsTrackMatcher.cpp" \
  "$PROJECT_DIR/Tests/DiscogsTrackMatcherTests.cpp"

compile_test DiscogsTagPreviewTests \
  "$PROJECT_DIR/src/Core/DiscogsTagPreview.cpp" \
  "$PROJECT_DIR/Tests/DiscogsTagPreviewTests.cpp"

compile_test DiscogsMultiValueTests \
  "$PROJECT_DIR/src/Core/DiscogsMultiValue.cpp" \
  "$PROJECT_DIR/Tests/DiscogsMultiValueTests.cpp"

"$BUILD_DIR/DiscogsCreditDataTests"
"$BUILD_DIR/DiscogsTrackNormalizerTests"
"$BUILD_DIR/DiscogsTrackMatcherTests"
"$BUILD_DIR/DiscogsTagPreviewTests"
"$BUILD_DIR/DiscogsMultiValueTests"
