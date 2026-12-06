# Discogger for foobar2000 on macOS (Apple Silicon)

This directory contains the native macOS port of `foo_discogger`, separate from the existing Windows implementation.

> **Port status: early functional development.** The native component bundle and lifecycle load successfully. The first metadata transport is now implemented: it fetches a Discogs release by numeric ID, parses its JSON response, and displays the main release fields and tracklist in a native AppKit alert. Database search, OAuth, tagging, artwork, and the complete GUI are not yet ported.

## Target

- Bundle: `foo_discogger.component`
- Architecture: `arm64` (Apple Silicon)
- SDK: official foobar2000 SDK `2026-12-03`
- C++ standard: C++20
- Deployment target: macOS 12.0
- UI technology: AppKit / Objective-C++

## Test the Discogs API transport

After installing the component, right-click a track in foobar2000 and choose:

**Tagging → Discogger → Look up Discogs release ID...**

Enter a numeric Discogs release ID. The component makes a read-only HTTPS request to `https://api.discogs.com/releases/{id}`, sends a descriptive User-Agent, parses the JSON response, and displays artist, year, country, format, track count, and a short tracklist. The result includes the Discogs release URL and attribution, with a button to open the release page.

The test command does not yet authenticate. Discogs endpoints that require credentials will return an explanatory HTTP error; OAuth and database search are the next implementation stages. The client disables local response caching and reports the rate-limit headers returned by Discogs.

## Local build

Requirements: Xcode and command-line tools, Homebrew, `sevenzip` and `xcodegen`.

```sh
brew install sevenzip xcodegen
./macos/Scripts/build.sh
```

On first run, the script downloads the SDK, builds its five required static libraries, generates `macos/foo_discogger.xcodeproj`, compiles for `arm64`, verifies the Mach-O architecture, and writes:

```text
macos/build/artifacts/foo_discogger-macos-arm64.zip
```

SDK downloads, generated projects, build products and artifacts are excluded from Git.

To use an already downloaded SDK, set `FB2K_SDK_ROOT` to the directory containing `pfc/` and `foobar2000/`:

```sh
FB2K_SDK_ROOT="/path/to/SDK-2026-12-03" ./macos/Scripts/build.sh
```

To download another official SDK release, set `FB2K_SDK_VERSION`. Check that release's notes before changing versions because SDK releases can change the required C++ standard and deployment target.

## GitHub Actions

`.github/workflows/main.yml` runs on an Apple Silicon `macos-26` runner for pushes and pull requests targeting `port/macos-arm64`. It verifies the runner architecture, builds the component, and uploads a ZIP artifact. Runs can also be started manually from the Actions tab.

## Porting principles

1. Preserve the Windows project and sources; make macOS changes under `macos/`.
2. Move only genuinely portable C++ into `macos/src/Core/` after auditing dependencies.
3. Put OS and foobar2000 integration behind macOS-specific adapters.
4. Implement the GUI with AppKit / Objective-C++, not ATL/WTL or emulated Win32 dialogs.
5. Port incrementally and preserve the existing Discogs workflow; a successful stub build is not a completed port.

See [PORTING_PLAN.md](PORTING_PLAN.md) for the source audit and implementation sequence.
