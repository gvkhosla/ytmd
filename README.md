# ytmd for Mac

A small native macOS app for [ytmd](https://github.com/gvkhosla/ytmd): SwiftUI interface, statically linked Rust engine, and system SQLite with FTS5. No Electron, WebView, server, model API, or account.

**Early development build, not a finished release.** The locally measured Apple Silicon release bundle is about **4.6 MB**, excluding the separately installed yt-dlp dependency. Other architectures and toolchains may produce different sizes. Import speed still depends on YouTube.

## Features

- Browse the existing local library, read timestamped passages, and open YouTube at a specific second.
- Filter titles or search captions across the library or within the selected video.
- Publisher chapters or generated five-minute sections, with opening previews.
- Copy transcripts, quotes with citations, or Markdown; regenerate Markdown files.
- Import YouTube captions through your installed yt-dlp, including bounded playlists/channels.
- Import local VTT, JSON3, or SRT caption files.
- Light/dark appearance, native controls, accessibility labels, and session restore.

## Build and run

Requires macOS 14+, the Xcode command-line tools with Swift 5.9+ support, and a current stable Rust toolchain. yt-dlp is required only for YouTube imports, not offline reading. Install it separately using your preferred package manager; the app never installs or updates it automatically.

```sh
make
open dist/ytmd.app
```

The build downloads Rust crates on first use, compiles Rust and Swift, generates an icon, and assembles an ad-hoc-signed `.app`. The engine is statically linked; Rust and Swift toolchains are **not** required to run the built app. It is not notarized, sandboxed, or packaged for the App Store. The build targets the host architecture, not a universal binary.

The app searches PATH and common locations such as `/opt/homebrew/bin`, `/usr/local/bin`, and `~/.local/bin` for yt-dlp. Settings can override its path and the library folder.

## Library compatibility and safety

The default library is `~/ytmd`, or `YTMD_DIR` when supplied to the app process. Browsing opens SQLite read-only. Import, export, and deletion deliberately write to the chosen library. Schema 2 is shared with the Python CLI; new libraries are created in the same format, schema 1 gets an additive chapters migration on writes, and legacy schema 0 libraries require migration by the Python CLI first. Newer schemas are refused.

SQLite is canonical; Markdown is a generated view. Existing saved videos are reused rather than automatically fetched again. Removing a video deletes its captions and generated Markdown after confirmation.

Captions must be available: there is no audio download or transcription fallback. Browser-cookie access is opt-in per import. Source text is untrusted data; captions may be inaccurate or incomplete. This app retrieves evidence, not AI answers.

**Back up your library before testing write operations.** Local caption-file imports currently replace the selected saved track without a second confirmation.

## Verification

```sh
make test
make parity CLI=/path/to/ytmd
```

The engine has 34 unit tests. The initial read-only compatibility run compared 197 values across a private local library of 12 videos: metadata, chapters, all sequential passages, freshly generated Markdown, search ranking/context, and section previews matched the Python CLI. That private library and screenshots are not included here.

`tests/parity.py` requires the Python ytmd CLI and a saved library. It follows read cursors and exports comparison Markdown to a temporary directory; it does not intentionally change a schema-2 library. Older libraries may be migrated by the Python CLI.

## Known limitations

- Live YouTube imports have not been end-to-end verified yet.
- Search-result selection and jump/highlight behavior need further UI testing.
- The sidebar currently loads at most 100 videos, with no load-more control.
- Cancel closes the import sheet but does not cancel an in-flight yt-dlp operation.
- Playlist imports in the UI do not yet stop subsequent requests after a rate-limit error.
- The native shell is a first pass; there are no automated SwiftUI tests yet.

## Structure

- `core/`: Rust parsing, chapters, schema-compatible SQLite storage, lexical search, yt-dlp adapter, Markdown, JSON/C ABI, tests, and debug CLI.
- `app/`: SwiftUI app, models, background engine bridge, settings, and C header.
- `scripts/`: app-bundle builder and deterministic icon generator.
- `tests/parity.py`: Python CLI compatibility checks.

The original Python CLI remains available for its agent-facing budgeted reads, evidence bundles, and verification workflows. This native app does not implement all those CLI contracts.

MIT licensed. Caption parsing and library behavior are derived from Geet Khosla's MIT-licensed [ytmd](https://github.com/gvkhosla/ytmd).
