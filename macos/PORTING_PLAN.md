# Discogger macOS porting plan

## Current baseline

The native target contains the SDK integration, a native `.component` bundle, an AppKit / Foundation integration layer, and Apple Silicon CI build scripts. The component loads in native foobar2000 on Apple Silicon. OAuth 1.0a with Keychain-backed credentials, database search with pagination, release-by-ID retrieval, and repeated search-window open/close are implemented and have been exercised on the user's Apple Silicon system.

The first platform-independent C++ release model is now in place. Both direct lookup and search-result selection parse the Discogs release response into the same model before displaying it. It preserves release metadata, community data, artists and track-scoped credits, labels, companies, series, formats, identifiers, artwork references, video URLs, and nested tracklist entries. Track durations are normalized to seconds where the Discogs value is valid. This is a domain-model foundation, not yet the original tagging engine.

### Implemented in the first functional slice

- Native Foundation HTTPS client for `GET /releases/{id}`.
- Discogs-specific User-Agent and JSON Accept header.
- Numeric release-ID validation and HTTP/network/JSON error reporting.
- Read-only parsing/display of title, artists, year, country, format, and tracklist.
- Discogs rate-limit header reporting.
- No persistent API response cache.
- A temporary native AppKit lookup prompt under **Tagging → Discogger**.

This is a transport and metadata proof of concept. It is not yet the full release-search/tagging workflow.

## Preserve the Windows implementation

Do not change the existing Windows solution, project, resources or source files as part of this port. Work under `macos/` and add platform-neutral code only after auditing transitive dependencies.

## Source audit

### Likely candidates for shared C++ logic (not yet confirmed portable)

- Discogs entities/data models: `entities.*` and selected parts of `discogs.*`.
- JSON conversion/helpers: `json_helpers.*`.
- Multivalue formatting/encoded arrays: `multiformat.*` and `string_encoded_array.*`.
- Track-matching algorithms: `track_matching_utils.*`.
- Metadata/tag transformation: `tags.*` and selected parts of `tag_writer.*`.

These files currently include `stdafx.h` or use foobar2000 SDK interfaces. Each candidate needs a platform-neutral header and compile/test pass before reuse.

### Windows-specific areas needing macOS replacements/adapters

- `stdafx.h` imports `windows.h`, ATL/WTL, Win32 `libPPUI` and Windows helper headers.
- Dialogs/list controls use `HWND`, window messages and WTL controls.
- `fetcher.cpp` uses Win32 `Sleep()` and `DWORD`; the new macOS transport uses Foundation networking instead.
- GDI+ artwork helpers need AppKit/CoreGraphics/ImageIO equivalents.
- Audit SQLite and OAuth separately; use macOS Keychain for any persistent credential material.

## Implementation sequence

### Phase A — SDK and lifecycle
- [x] Build and load the native skeleton.
- [x] Verify component identity, version, logging and clean shutdown.

### Phase B — Discogs API and metadata
- [x] Implement release-by-ID HTTPS transport.
- [x] Parse and display core release metadata.
- [x] Respect response rate-limit information and avoid persistent response caching.
- [x] Implement database search and pagination.
- [x] Add OAuth 1.0a credentials and request signing.

### Phase C — portable domain and tagging core
- [x] Introduce a platform-independent C++ release/track model and native Foundation JSON adapter.
- [ ] Complete the legacy entity model, including track-position normalization, disc grouping, credit distribution, and any remaining tag-exposed fields.
- [ ] Port tag mapping, multivalue formatting, and track-matching logic.
- [ ] Add foobar2000 metadata read/write integration.

### Phase D — macOS integration and AppKit interface
1. Preferences and OAuth setup / Keychain storage.
2. Find Artist / Find Release.
3. Track matching.
4. Tag mapping and preview.
5. Artwork selection, download and writing.
6. Context menus, history, help and import/export.

### Phase E — functional verification
- Test OAuth identity, Discogs search, pagination, rate limiting and retries.
- Test model parsing against representative Discogs releases, including headings, indexes, subtracks, multi-disc releases, extra artist credits, and missing/irregular durations.
- Test exact release selection, matching and multivalue tags.
- Test write/update modes on copied test audio files.
- Test artwork downloads and supported artwork types.
- Test cancellation, unload/reload, persistence and error handling.
- Verify on Apple Silicon foobar2000 and confirm the Windows build remains unaffected.

## Definition of done

The port is not complete merely because Xcode produces a `.component`. It is complete when the native macOS component reproduces Discogger's documented tagging, preview, configuration, OAuth, matching and artwork workflows without Windows compatibility layers.
