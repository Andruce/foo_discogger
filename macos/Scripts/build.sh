#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "`{BASH_SOURCE[0]}")" && pwd)"
PROJECT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
SDK_VERSION="`{FB2K_SDK_VERSION:-2026-12-03}"

if [[ -z "`{FB2K_SDK_ROOT:-}" ]]; then
    FB2K_SDK_ROOT="$PROJECT_DIR/.sdk/SDK-`{SDK_VERSION}"
fi
mkdir -p "$FB2K_SDK_ROOT"
FB2K_SDK_ROOT="$(cd "$FB2K_SDK_ROOT" && pwd)"
export FB2K_SDK_ROOT FB2K_SDK_VERSION="$SDK_VERSION"

for tool in xcodebuild xcodegen lipo; do
    command -v "$tool" >/dev/null 2>&1 || {
        echo "Required tool '$tool' was not found. Install Xcode command-line tools and run: brew install xcodegen sevenzip" >&2
        exit 1
    }
done

"$SCRIPT_DIR/build_sdk.sh"

echo "Generating Xcode project..."
(
    cd "$PROJECT_DIR"
    xcodegen generate --spec project.yml
)

BUILD_DIR="$PROJECT_DIR/build"
DERIVED_DATA="$BUILD_DIR/DerivedData"
mkdir -p "$BUILD_DIR/artifacts"

echo "Building foo_discogger.component for arm64..."
xcodebuild \
    -project "$PROJECT_DIR/foo_discogger.xcodeproj" \
    -scheme foo_discogger \
    -configuration Release \
    -destination 'generic/platform=macOS' \
    -derivedDataPath "$DERIVED_DATA" \
    ARCHS=arm64 \
    ONLY_ACTIVE_ARCH=NO \
    MACOSX_DEPLOYMENT_TARGET=12.0 \
    FB2K_SDK_ROOT="$FB2K_SDK_ROOT" \
    CODE_SIGNING_ALLOWED=NO \
    build

COMPONENT="$DERIVED_DATA/Build/Products/Release/foo_discogger.component"
BINARY="$COMPONENT/Contents/MacOS/foo_discogger"
ARTIFACT="$BUILD_DIR/artifacts/foo_discogger-macos-arm64.zip"

[[ -d "$COMPONENT" ]] || {
    echo "Expected component bundle was not produced: $COMPONENT" >&2
    exit 1
}
[[ -f "$BINARY" ]] || {
    echo "Expected component executable was not produced: $BINARY" >&2
    exit 1
}

lipo -verify_arch arm64 "$BINARY"
file "$BINARY"
rm -f "$ARTIFACT"
ditto -c -k --sequesterRsrc --keepParent "$COMPONENT" "$ARTIFACT"

echo
echo "Build succeeded."
echo "Component: $COMPONENT"
echo "Package:   $ARTIFACT"
