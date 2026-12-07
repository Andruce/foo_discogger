# Discogger macOS porting plan

## Current baseline

The native target contains the SDK integration, a native `.component` bundle, an AppKit / Foundation integration layer, and Apple Silicon CI build scripts. The component loads in native foobar2000 on Apple Silicon. OAuth 1.0a with Keychain-backed credentials, database search with pagination, release-by-ID retrieval, and repeated search-window open/close are implemented and have been exercised on the user's Apple Silicon system.

The first platform-independent C++ release model is now in place. Both direct lookup and search-result selection parse the Discogs release response into the same model before displaying it. It preserves release metadata, community data, artists and track-scoped credits, labels, companies, series, formats, identifiers, artwork references, video URLs, and nested tracklist entries. Track durations are normalized to seconds where the Discogs value is valid.

A separate native track normalizer now converts those entries into discs and playable tracks. It handles explicit disc/track positions, common vinyl side notation (A1/B1/C1/D1), known format prefixes (for example CD1-01), headings, index/subtrack nesting, and hidden suffixes. Unknown position formats can be retained in source order with a warning, rather than being silently treated as confidently parsed. The release preview now uses the normalized disc structure. Focused C++ tests are included in the Apple Silicon workflow. This is still the foundation for matching/tagging, not the original tagging engine.

The selected-file matching flow now opens a native AppKit editor after release normalization. It displays each selected file's title/artist, DISCNUMBER/TRACKNUMBER values, and duration next to a selector for normalized Discogs tracks. Users can override or clear assignments and restore the initial suggestion. The editor rejects duplicate targets and requires every selected file to have a unique assignment before confirmation. Confirmation is deliberately review-only at this stage: the mapping is shown to the user but is not persisted or applied to file metadata.

After a mapping is confirmed, a native AppKit tag-mapping editor opens before preview. The editor supports destination tag names, selection of one of the currently supported Discogs source fields, independent write-if-blank and update-existing permissions, adding/removing mappings, restoring defaults, and saving settings in macOS user defaults. A separate context-menu command opens the editor directly. The preview engine is now driven by these saved mapping definitions, so changing a destination tag name or update policy changes the preview behavior. Existing metadata is snapshotted across all tag names, including user-defined destinations, and field lookup is case-insensitive. Multi-value metadata is retained as arrays, and joined artist names respect Discogs join phrases. Formatting expressions are now evaluated through foobar2000's native `titleformat_compiler` and `titleformat_object::run_hook`. The native hook resolves the current release/disc/track model fields and standard file metadata falls through to the SDK file-info hook. Initial one-dimensional array support includes `$join`, `$joinnames`, `$unique`, `$first`, `$last`, `$element`, `$length`, and `$flatten`. This is intentionally partial: nested array transformations, the rest of Discogger's custom function set, prompt/persistent-variable functions, and cross-file metadata functions are not yet ported. A custom expression is used when its source-field selector is empty. The preview remains read-only and metadata writing is still outstanding.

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
- [ ] Complete the legacy entity model, including full Roman/alphabetic notation handling, hidden-track policy, format-aware disc boundaries, credit distribution, and any remaining tag-exposed fields.
- [x] Normalize common Discogs track positions into a disc/track representation and display the normalized structure in release previews.
- [x] Add focused native tests for multi-disc positions, vinyl sides, headings/indexes, artist inheritance, durations, and sequential fallback.
- [x] Implement a platform-independent matching engine for duration matching, DISCNUMBER/TRACKNUMBER matching, strategy conflicts, and sequential-assumption fallback.
- [x] Connect selected foobar2000 file metadata and durations to the matching engine and preview proposed mappings with diagnostics.
- [x] Add an AppKit editor for editable per-file manual mappings, duplicate-target prevention, and reset-to-suggestion. Accepted mappings are currently review-only and are not yet persisted.
- [x] Add a read-only preview for supported Discogs source fields, existing/proposed multivalue data, and configurable add/update/keep/unchanged policy.
- [x] Add a native AppKit mapping editor for destination tag names, supported source-field selection, independent write/update flags, add/remove/default controls, and persistent macOS user-default settings.
- [x] Include existing metadata for arbitrary tag names in the preview snapshot.
- [x] Connect mapping expressions to foobar2000's native Title Formatting compiler and hook; resolve the first release/disc/track field subset and basic one-dimensional array functions.
- [ ] Complete Discogger Title Formatting compatibility, including nested arrays, all multi-value functions, prompts, persistent values, and cross-file metadata.
- [ ] Expand the native source-field set to cover every built-in Windows mapping.
- [ ] Add foobar2000 metadata write/update integration.

### Phase D — macOS integration and AppKit interface
1. Preferences and OAuth setup / Keychain storage.
2. Find Artist / Find Release.
3. Track matching (native assignment editor implemented; runtime verification pending).
4. Tag mapping and preview (editable persistent mapping UI and read-only expression preview implemented; remaining Title Formatting functions and metadata writing remain).
5. Artwork selection, download and writing.
6. Context menus, history, help and import/export.

### Phase E — functional verification
- Test OAuth identity, Discogs search, pagination, rate limiting and retries.
- Test model parsing and track normalization against representative Discogs releases, including headings, indexes, subtracks, multi-disc releases, extra artist credits, Roman/alphabetic positions, and missing/irregular durations.
- Test duration matching, DISCNUMBER/TRACKNUMBER matching, duplicate detection, strategy conflicts, and sequential fallback.
- Test selected-file metadata capture and the editable AppKit mapping editor in native foobar2000, including duplicate prevention, reset, cancellation, and component unload.
- Test exact release selection, user-corrected matching, artist join phrases, multivalue tag previews, add-only versus update-enabled actions, and canonical title corrections.
- Test write/update modes on copied test audio files.
- Test artwork downloads and supported artwork types.
- Test cancellation, unload/reload, persistence and error handling.
- Verify on Apple Silicon foobar2000 and confirm the Windows build remains unaffected.

## Definition of done

The port is not complete merely because Xcode produces a `.component`. It is complete when the native macOS component reproduces Discogger's documented tagging, preview, configuration, OAuth, matching and artwork workflows without Windows compatibility layers.
