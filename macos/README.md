# Discogger for foobar2000 on macOS (Apple Silicon)

This directory contains the native macOS port of `foo_discogger`, separate from the existing Windows implementation.

> **Port status: native API/search, release-domain model, editable track matching, Title Formatting compatibility subset, and confirmed tag write/update path.** The native component bundle and lifecycle load successfully. Discogs OAuth 1.0a authorization is implemented with credentials stored in macOS Keychain. The component can fetch releases by ID, search the Discogs release database with paginated native results, and parse selected releases into a platform-independent C++ model. The model captures release metadata, credits, labels, formats, identifiers, images, videos, and nested tracklist entries. A track normalizer groups common CD and vinyl position schemes into discs, retains heading/index context, and is used in release previews. A platform-independent matcher supports duration matching and DISCNUMBER/TRACKNUMBER matching, detects conflicting strategies, and can offer an unconfirmed sequential-order suggestion. The search command reads selected-file metadata and opens an AppKit editor for per-file Discogs track assignments. Confirming a unique one-to-one mapping opens a tag preview comparing existing and proposed values for a supported subset of the built-in default fields, with add/update/preserve/unchanged actions. The preview follows the original default write/update behavior; most standard fields are add-only, while Discogs rating/vote fields may update existing values. A native expression path now compiles and evaluates custom scripts with foobar2000's Title Formatting engine and resolves selected Discogger release/disc/track fields. The native hook passes custom expressions through a portable encoded-array engine. The implemented pure functions include recursive `$join` / `$joinnames`, `$zip` / `$zip2`, `$split`, `$array` / `$arrayn`, `$unique`, `$first` / `$last` / `$element` / `$length`, `$flatten`, multi-value string operations (trim, replace, regex search, comparisons, wrapping, and padding), numeric operations (arithmetic, rounding, min/max, and length comparisons), boolean operations, `$contains` / `$filter`, reductions (`$any`, `$all`, `$count`, `$sum`), and recursive versus shallow `$extend` / `$append` variants. The hook supports read-only `$multi_meta` for the current file and `$multi_meta_files` for the selected-file set. `$pput`, `$pputs`, and `$pget` share a transient variable store across expressions for the same file during one preview operation, with stores isolated between files. Release- and track-level `CREDITS_ROLES`, `CREDITS_SHORT_ROLES`, and nested `CREDITS_ARTISTS_*` fields are derived from the parsed `extraartists` entries. Compatibility work continues: interactive `$prompt`, `$isvarious` and its configurable prefix list, release-level credit-to-track distribution, and some less common array edge cases still need implementation and comparison. An explicit, separately confirmed **Write Tags** action now submits Add/Update plans through foobar2000's asynchronous file metadata writer. It re-reads each file immediately before applying changes and validates all planned fields for that file before mutating any of them; if one field is stale, that file's entire group is rejected. The writer never clears or deletes fields, preserves the order of proposed values, and validates standard Discogs ID destinations. The native writer currently stores every proposed array element as a separate metadata value; the Windows configurable `multivalue_fields` list and its semicolon-flattening policy are not yet ported. The new write path has passed Apple Silicon CI build and regression tests, but still needs manual validation against disposable audio-file copies in foobar2000. The remaining original workflows are still under development.

## Target

- Bundle: `foo_discogger.component`
- Architecture: `arm64` (Apple Silicon)
- SDK: official foobar2000 SDK `2026-12-03`
- C++ standard: C++20
- Deployment target: macOS 12.0
- UI technology: AppKit / Objective-C++

## Connect to Discogs and search releases

1. Create an application in Discogs under **Settings → Developers** and keep its Consumer Key and Consumer Secret available locally.
2. In foobar2000, right-click a track and choose **Tagging → Discogger → Connect Discogs account...**. Enter the application credentials, approve the app in your browser, and paste the OAuth verifier when prompted. Consumer credentials and OAuth tokens are stored in macOS Keychain.
3. Choose **Tagging → Discogger → Search Discogs database...**. Enter an artist, a release title, or both. The native result table shows 25 releases per page and supports Previous/Next navigation. Select a result and choose **Fetch selected** to retrieve the full release record.
4. **Tagging → Discogger → Look up Discogs release ID...** remains available for direct numeric-ID testing.

Database search uses the authenticated `GET /database/search` endpoint with `type=release`, artist/release-title filters, and the `page` / `per_page` pagination parameters. Selecting a result fetches its full `/releases/{id}` record. Both requests send the component User-Agent and use the OAuth credentials from Keychain.

The search and lookup UI previews release details from the shared native domain model and shows normalized discs/tracks. The normalizer, matcher, and default tag-preview model have focused C++ tests run by Apple Silicon CI. Roman/alphabetic position normalization and the original hidden-track/format rules remain incomplete. When files are selected, **Fetch selected** opens the track-matching editor. Each row shows the selected file's title/artist and source disc number, track number, and duration; the target selector lists normalized Discogs tracks. The user can change or clear an assignment, restore the automatic suggestion, and confirm only when every selected file has a unique target. Confirmation opens a read-only tag preview for common built-in fields such as ARTIST, TITLE, ALBUM, DATE, GENRE, ALBUM ARTIST, track/disc numbering, STYLE, label/catalog data, release identifiers, and rating/votes. The preview compares the selected files' existing multi-value metadata with the proposed Discogs values and labels each row according to the original default add/update policy. For example, an existing TITLE is displayed but not replaced by the default add-only mapping; Discogs rating/vote fields retain their default update-enabled behavior. The mapping editor persists its settings, and a custom expression is evaluated when its source-field selector is left blank. Expression evaluation uses foobar2000's native compiler with the current Discogger hook subset described above. The preview includes an explicit **Write Tags** action. A confirmation dialog summarizes the number of additions/replacements and explains the stale-snapshot behavior; Cancel is the default choice. The operation changes the audio files, not just foobar2000's database. The current native writer stores multiple proposed values as repeated metadata entries for every destination field. This differs from the original Windows component's configurable `multivalue_fields` preference, which can flatten other fields with semicolons; porting that preference remains outstanding. The write path has passed CI but should first be exercised on disposable copies before being used on a library.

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
