#!/usr/bin/env bash
set -euo pipefail

SDK_VERSION="${FB2K_SDK_VERSION:-2026-12-03}"
SDK_ROOT="${FB2K_SDK_ROOT:?FB2K_SDK_ROOT must be set by build.sh}"

mkdir -p "$SDK_ROOT"
SDK_ROOT="$(cd "$SDK_ROOT" && pwd)"

if [[ ! -f "$SDK_ROOT/pfc/pfc.xcodeproj/project.pbxproj" ]]; then
    command -v 7zz >/dev/null 2>&1 || {
        echo "7zz is required to extract the official foobar2000 SDK. Install it with: brew install sevenzip" >&2
        exit 1
    }

    command -v curl >/dev/null 2>&1 || {
        echo "curl is required to download the official foobar2000 SDK." >&2
        exit 1
    }

    TEMP_DIR="$(mktemp -d)"
    trap 'rm -rf "$TEMP_DIR"' EXIT
    SDK_ARCHIVE="$TEMP_DIR/SDK-${SDK_VERSION}.7z"
    EXTRACT_DIR="$TEMP_DIR/extracted"
    mkdir -p "$EXTRACT_DIR"

    echo "Downloading official foobar2000 SDK ${SDK_VERSION}..."
    curl --fail --location --retry 3 \
        "https://www.foobar2000.org/downloads/SDK-${SDK_VERSION}.7z" \
        --output "$SDK_ARCHIVE"

    echo "Extracting SDK..."
    7zz x "$SDK_ARCHIVE" "-o${EXTRACT_DIR}" -y >/dev/null

    PFC_PROJECT_FILE="$(find "$EXTRACT_DIR" -type f -path '*/pfc/pfc.xcodeproj/project.pbxproj' -print -quit)"
    if [[ -z "$PFC_PROJECT_FILE" ]]; then
        echo "Could not find pfc/pfc.xcodeproj in the downloaded SDK archive." >&2
        exit 1
    fi

    SDK_SOURCE="${PFC_PROJECT_FILE%/pfc/pfc.xcodeproj/project.pbxproj}"
    rm -rf "$SDK_ROOT"
    mkdir -p "$SDK_ROOT"
    ditto "$SDK_SOURCE" "$SDK_ROOT"
fi

SDK_PROJECTS=(
    "$SDK_ROOT/pfc/pfc.xcodeproj"
    "$SDK_ROOT/foobar2000/SDK/foobar2000_SDK.xcodeproj"
    "$SDK_ROOT/foobar2000/shared/shared.xcodeproj"
    "$SDK_ROOT/foobar2000/helpers/foobar2000_SDK_helpers.xcodeproj"
    "$SDK_ROOT/foobar2000/foobar2000_component_client/foobar2000_component_client.xcodeproj"
)

SDK_LIBRARIES=(
    "$SDK_ROOT/pfc/build/Release/libpfc.a"
    "$SDK_ROOT/foobar2000/SDK/build/Release/libfoobar2000_SDK.a"
    "$SDK_ROOT/foobar2000/shared/build/Release/libshared.a"
    "$SDK_ROOT/foobar2000/helpers/build/Release/libfoobar2000_SDK_helpers.a"
    "$SDK_ROOT/foobar2000/foobar2000_component_client/build/Release/libfoobar2000_component_client.a"
)

for project in "${SDK_PROJECTS[@]}"; do
    [[ -d "$project" ]] || {
        echo "Required SDK Xcode project is missing: $project" >&2
        exit 1
    }
done

NEED_SDK_BUILD=0
for library in "${SDK_LIBRARIES[@]}"; do
    [[ -f "$library" ]] || NEED_SDK_BUILD=1
done

if [[ "$NEED_SDK_BUILD" -eq 1 ]]; then
    echo "Building the foobar2000 SDK static libraries for arm64..."
    BUILD_SETTINGS=(
        -configuration Release
        -sdk macosx
        ARCHS=arm64
        ONLY_ACTIVE_ARCH=NO
        MACOSX_DEPLOYMENT_TARGET=12.0
        build
    )

    # Build dependencies in order: PFC, SDK, shared, helpers, component client.
    for project in "${SDK_PROJECTS[@]}"; do
        echo "==> $(basename "$project")"
        xcodebuild -project "$project" "${BUILD_SETTINGS[@]}"
    done
else
    echo "Found all prebuilt foobar2000 SDK static libraries; skipping SDK rebuild."
fi

for library in "${SDK_LIBRARIES[@]}"; do
    [[ -f "$library" ]] || {
        echo "SDK build did not produce the expected library: $library" >&2
        exit 1
    }
    lipo -verify_arch arm64 "$library" || {
        echo "SDK library is not an arm64 binary: $library" >&2
        exit 1
    }
done

echo "foobar2000 SDK is ready: $SDK_ROOT"
