# Discogger macOS porting plan

## Current baseline

The native target currently contains the SDK include wrapper, a component version declaration, a minimal `initquit` lifecycle service, a `.component` bundle configuration, and Apple Silicon build/package scripts.

No Windows source files are included in the Xcode target yet. Most existing translation units include Windows-only `stdafx.h`, which brings in Win32, ATL, WTL, Windows foobar2000 helpers and Win32 `libPPUI` implementations.

## Preserve the Windows implementation

Do not change the existing Windows solution, project, resources or source files as part of this port. Work under `macos/` and add platform-neutral code only after auditing transitive dependencies.

The Windows component name/version are declared in `main.cpp` and `version.h`. The macOS target retains Discogger's identity and `1.0.22.3` version, but uses the native `foo_discogger.component` filename.

## Source audit

### Likely candidates for shared C++ logic (not yet confirmed portable)

- Discogs entities/data models: `entities.*` and selected parts of `discogs.*`.
- JSON conversion/helpers: `json_helpers.*`.
- Multivalue formatting/encoded arrays: `multiformat.*` and `string_encoded_array.*`.
- Track-matching algorithms: `track_matching_utils.*`.
- Metadata/tag transformation: `tags.*` and selected parts of `tag_writer.*`.

These files currently include `stdafx.h` or use foobar2000 SDK interfaces. Each candidate needs platform-neutral headers and a compile/test pass before reuse.

### Windows-specific areas needing macOS replacements/adapters

- `stdafx.h` imports `windows.h`, `WinUser.h`, ATL/WTL, Win32 `libPPUI` and Windows helper headers.
- Dialogs/list controls: `configuration_dialog.*`, `find_release_dialog.*`, `track_matching_dialog.*`, `preview_dialog.*`, `tag_mappings_dialog.*` and related `*_ILO.*` files use `HWND`, window messages and WTL controls.
- `utils.cpp` contains Win32 window, font, DLL and OS-version helpers.
- `fetcher.cpp` uses Win32 `Sleep()` and `DWORD`. Replace waits with portable C++ timing; retain the foobar2000 HTTP service only after validating macOS support.
- `CGdiPlusBitmap.h` and GDI+ artwork helpers need AppKit/CoreGraphics/ImageIO equivalents.
- Audit SQLite: choose either a portable amalgamation build or macOS system SQLite consistently.
- Audit OAuth: TLS, randomness, URL encoding and credential storage; consider macOS Keychain for stored credentials.

## Implementation sequence

### Phase A — SDK and lifecycle
- Build and load the native skeleton.
- Verify component identity, version, logging and clean shutdown.
- Keep the target arm64-only until Intel macOS support is deliberately added.

### Phase B — portable domain layer
- Remove `stdafx.h` from candidate code and introduce platform-neutral headers.
- Port/test entities, JSON processing, release models, tag mapping, formatting and track matching.
- Place I/O, threading, persistence and SDK access behind narrow interfaces.

### Phase C — macOS integration
- Implement component services using the macOS foobar2000 SDK.
- Implement networking, OAuth storage, filesystem paths, artwork processing and cancellation with supported macOS APIs.
- Respect SDK callback and service lifetimes.

### Phase D — AppKit interface
1. Preferences/configuration and OAuth setup.
2. Find Artist / Find Release.
3. Track matching.
4. Tag mapping and preview.
5. Artwork selection, download and writing.
6. Context menus, history, help and import/export.

### Phase E — functional verification
- Test OAuth identity, Discogs search, rate limiting and retries.
- Test exact release selection, matching and multivalue tags.
- Test write/update modes on copied test audio files.
- Test artwork downloads and supported artwork types.
- Test cancellation, unload/reload, persistence and error handling.
- Verify on Apple Silicon foobar2000 and confirm the Windows build remains unaffected.

## Definition of done

The port is not complete merely because Xcode produces a `.component`. It is complete when the native macOS component reproduces Discogger's documented tagging, preview, configuration, OAuth, matching and artwork workflows without Windows compatibility layers.
