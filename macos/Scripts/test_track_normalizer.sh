#!/usr/bin/env bash
set -euo pipefail

PROJECT_DIR="$(pwd)/macos"
BUILD_DIR="$PROJECT_DIR/build/tests"
mkdir -p "$BUILD_DIR"

clang++ \
  -std=c++20 \
  -Wall -Wextra -pedantic \
  -I "$PROJECT_DIR/src/Core" \
  "$PROJECT_DIR/src/Core/DiscogsCreditData.cpp" \
  "$PROJECT_DIR/Tests/DiscogsCreditDataTests.cpp" \
  -o "$BUILD_DIR/DiscogsCreditDataTests"

clang++ \
  -std=c++20 \
  -Wall -Wextra -pedantic \
  -I "$PROJECT_DIR/src/Core" \
  "$PROJECT_DIR/src/Core/DiscogsTrackNormalizer.cpp" \
  "$PROJECT_DIR/Tests/DiscogsTrackNormalizerTests.cpp" \
  -o "$BUILD_DIR/DiscogsCreditDataTests"
"$BUILD_DIR/DiscogsTrackNormalizerTests"

clang++ \
  -std=c++20 \
  -Wall -Wextra -pedantic \
  -I "$PROJECT_DIR/src/Core" \
  "$PROJECT_DIR/src/Core/DiscogsTrackNormalizer.cpp" \
  "$PROJECT_DIR/src/Core/DiscogsTrackMatcher.cpp" \
  "$PROJECT_DIR/Tests/DiscogsTrackMatcherTests.cpp" \
  -o "$BUILD_DIR/DiscogsTrackMatcherTests"

clang++ \
  -std=c++20 \
  -Wall -Wextra -pedantic \
  -I "$PROJECT_DIR/src/Core" \
  "$PROJECT_DIR/src/Core/DiscogsTagPreview.cpp" \
  "$PROJECT_DIR/Tests/DiscogsTagPreviewTests.cpp" \
  -o "$BUILD_DIR/DiscogsTagPreviewTests"

clang++ \
  -std=c++20 \
  -Wall -Wextra -pedantic \
  -I "$PROJECT_DIR/src/Core" \
  "$PROJECT_DIR/src/Core/DiscogsMultiValue.cpp" \
  "$PROJECT_DIR/Tests/DiscogsMultiValueTests.cpp" \
  -o "$BUILD_DIR/DiscogsMultiValueTests"

"$BUILD_DIR/DiscogsTrackNormalizerTests"
"$BUILD_DIR/DiscogsTrackMatcherTests"
"$BUILD_DIR/DiscogsTagPreviewTests"
"$BUILD_DIR/DiscogsMultiValueTests"
