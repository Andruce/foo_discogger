#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
BUILD_DIR="$PROJECT_DIR/build/tests"
mkdir -p "$BUILD_DIR"

clang++ \
  -std=c++20 \
  -Wall -Wextra -pedantic \
  -I "$PROJECT_DIR/src/Core" \
  "$PROJECT_DIR/src/Core/DiscogsMultiValue.cpp" \
  "$PROJECT_DIR/Tests/DiscogsMultiValueTests.cpp" \
  -o "$BUILD_DIR/DiscogsMultiValueTests"

clang++ \
  -std=c++20 \
  -Wall -Wextra -pedantic \
  -I "$PROJECT_DIR/src/Core" \
  "$PROJECT_DIR/src/Core/DiscogsTrackNormalizer.cpp" \
  "$PROJECT_DIR/Tests/DiscogsTrackNormalizerTests.cpp" \
  -o "$BUILD_DIR/DiscogsTrackNormalizerTests"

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

"$BUILD_DIR/DiscogsMultiValueTests"
"$BUILD_DIR/DiscogsTrackNormalizerTests"
"$BUILD_DIR/DiscogsTrackMatcherTests"
"$BUILD_DIR/DiscogsTagPreviewTests"
