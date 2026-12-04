# ytmd for Mac

Follow public YouTube channels in a native Mac inbox. Save the videos worth coming back to, then search what was actually said. SwiftUI, Rust, and SQLite with FTS5. No account or model API required.

**[Download the Mac preview](https://github.com/gvkhosla/ytmd-app/releases/tag/v0.2.0-preview.1)** · macOS 14+ · Apple silicon · ad-hoc signed, not notarized. The source also builds on compatible Intel Macs. macOS may block the downloaded preview; build from source if you prefer not to open a non-notarized build.

## First run

1. In **Inbox**, follow a public channel by ID or paste its `https://www.youtube.com/channel/UC…` link. On YouTube, use **Share channel → Copy channel ID** if you only have an @handle. Follow up to 12 channels; public uploads from the last seven days appear together. No cookies or login are sent for feeds.
2. Choose **Save captions…** on an upload or **Add a video…** to paste a link. Saving YouTube captions still needs yt-dlp and an available caption track; opening an upload on YouTube does not.
3. Switch to **Library** to search and read saved captions offline. Unfollowing a channel leaves already saved captions alone.

The preview keeps followed channel IDs in Mac settings. It doesn’t automatically save captions, read watch history, import your whole YouTube account, or generate AI briefs. The optional [Executor handoff](integrations/executor/README.md) imports a file of selected channel IDs, not account credentials.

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

The engine has 34 unit tests. `make test` also checks the Inbox’s ID parsing, JSON import, feed parsing, safe links, and seven-day window without using the network. The initial read-only compatibility run compared 197 values across a private local library of 12 videos: metadata, chapters, all sequential passages, freshly generated Markdown, search ranking/context, and section previews matched the Python CLI. That private library and screenshots are not included here.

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
