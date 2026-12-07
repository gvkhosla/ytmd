# ytmd for Mac

Know what’s worth watching. Follow the YouTube channels you learn from, save a video in one click, and the coding agent you already use writes a brief: the argument, where to start, and the key moments, each linked to the second it’s said. Every quote in a brief is checked word for word against the saved captions. SwiftUI, Rust, and SQLite with FTS5. No account or model API key.

**[Download the Mac preview](https://github.com/gvkhosla/ytmd/releases)** · macOS 14+ · Apple silicon · ad-hoc signed, not notarized. If macOS blocks it, right-click the app and choose Open, or build from source.

One download gives you the app, the `ytmd` CLI and its agent skill. On first run the app offers to set them up for Pi, Claude Code and Codex; see [Use the app and skill together](#use-the-app-and-skill-together).

## First run

1. **Follow a channel.** Click **Follow a Channel…** in the sidebar and paste an `@handle`, a channel link, or a link to any of its videos. Up to 12 channels. Feeds are public RSS; no cookies or login are sent.
2. **Save & Brief.** Hover a video in the Inbox and click **Save & Brief**. ytmd saves its captions (with yt-dlp), then asks your agent for a brief in the background. Two briefs run at a time; more are queued.
3. **Read the brief.** Open the video: summary, who it’s for, where to start if you have five minutes, and 4–7 key moments with timestamps and quotes. Click a timestamp to watch from there, or switch to **Transcript** to read around it.
4. **Search.** Type in the toolbar to search titles and every saved caption at once.

### How briefs work

ytmd sends the saved captions (up to about 45,000 tokens; longer videos are cut and the brief says so) on stdin to Pi, Claude Code, or Codex, whichever is installed, chosen in **Settings → Briefs**. Tools are disabled and nothing is persisted by the agent. The agent replies with JSON; ytmd then checks each quote against the captions, snaps each timestamp to a real passage, and marks unmatched quotes as **Paraphrased**. Briefs are stored as JSON in `<library>/briefs/VIDEO_ID.json`. A brief is the agent’s interpretation: quotes are verified, conclusions are not.

`swift run --package-path app BriefProbe VIDEO_ID [pi|claude|codex] [--save ~/ytmd]` writes a brief from the command line through the same code path.

Saved videos also keep the agent handoffs: **Ask Your Agent** copies a request with this video as evidence, and **Apply to a Repo…** asks your agent to write a decision note under `.ytmd/decisions/` that ytmd shows when you come back. The optional [Executor handoff](integrations/executor/README.md) imports a file of selected channel IDs, not account credentials.

## Features

- Inbox of recent uploads from followed channels, a Library grid, and per-channel pages, with thumbnails.
- One-click **Save & Brief**, a brief queue, and **Brief N more** to brief an existing library.
- Briefs with verified quotes, a suggested starting point, and caveats; rewrite with any installed agent.
- Search titles and captions across the library from the toolbar, with matches highlighted.
- Publisher chapters or generated five-minute sections, with opening previews.
- Copy transcripts, quotes with citations, or Markdown; regenerate Markdown files.
- Import YouTube captions through your installed yt-dlp, including bounded playlists/channels.
- Import local VTT, JSON3, or SRT caption files.
- **Use with Agent** for whole videos, publisher chapters, generated time sections, or individual passages. Choose explain, learn, or apply; add your task and optionally other visible saved videos.
- Library-pinned requests that let your agent retrieve bounded evidence without copying a transcript into the prompt.
- Local evidence links (`ytmd://video/VIDEO_ID?t=SECONDS`) that open saved passages without fetching anything.
- The ytmd CLI and agent skill bundled in the app, with one-screen setup for Pi, Claude Code and Codex.
- Agent Integration settings: bundled vs installed CLI, diagnostics, library mismatch warnings, installed-skill status, and explicitly confirmed skill refresh.
- Light/dark appearance, native controls, accessibility labels, session restore, and library refresh when returning from your agent.

## Apply a talk to a repo

Choose **Apply to Repo…** on a video (or **Apply This Passage to Repo…** in a passage’s context menu) and select the Git root. Enter the decision you need, copy the request, and paste it into your coding agent. It may create one new `.ytmd/decisions/<id>.md` note, not change your code. The status strip shows whether the note is pending, ready, or unreadable. Return to the app and choose **Review decision…**, including after reopening it. Open the cited passage in the original library and the current source file in TextEdit. A matching quote confirms words in the saved captions, not the recommendation. The app remembers only the latest handoff; previous Markdown notes stay in their repos.

## Build and run

Requires macOS 14+, the Xcode command-line tools with Swift 5.9+ support, and a current stable Rust toolchain. yt-dlp is required only for YouTube imports, not offline reading. Install it separately using your preferred package manager; the app never installs or updates it automatically.

```sh
make
open dist/ytmd.app
```

The build downloads Rust crates on first use, compiles Rust and Swift, generates an icon, and assembles an ad-hoc-signed `.app`. The engine is statically linked; Rust and Swift toolchains are **not** required to run the built app. It is not notarized, sandboxed, or packaged for the App Store. The build targets the host architecture, not a universal binary.

The app searches PATH and common locations such as `/opt/homebrew/bin`, `/usr/local/bin`, and `~/.local/bin` for yt-dlp. Settings can override its path and the library folder.

## Use the app and skill together

The app bundles the ytmd CLI, its `SKILL.md` and `LICENSE` in `ytmd.app/Contents/Resources/cli/`. The CLI needs Python 3.9 or newer; the app runs the bundled copy with `/usr/bin/python3` (from the Xcode command-line tools) after checking its version.

1. **Set up once.** On first run, if no `ytmd` is on your PATH or no agent has the skill, the app shows **Use ytmd from your coding agent too**. Choose the detected agents and click **Set up**, or **Not now**; it is offered once. You can open it again from **Settings → Agent Integration → Set up CLI & skill…**. Setup:
   - copies the bundled CLI, skill and license to `~/Library/Application Support/ytmd/cli/` (running setup again after an app update refreshes that copy);
   - links `~/.local/bin/ytmd` to that copy, unless something the app did not create is already there, which is left alone;
   - runs `ytmd skill --agent <agent>` for each chosen agent (Pi and Codex share `~/.agents/skills/ytmd`, Claude Code uses `~/.claude/skills/ytmd`);
   - never edits shell profiles. If `~/.local/bin` is not on your terminal's PATH, it tells you the line to add.
2. **Check the CLI.** **Settings → Agent Integration** shows which CLI the app uses: one on your PATH, one you chose, or the copy bundled with the app (used only when no other is found). You can still install the CLI yourself with the [ytmd setup instructions](https://gvkhosla.github.io/ytmd/llms.txt). Diagnostics do not install dependencies or check YouTube connectivity.
3. **Refresh the skill.** Choose an agent and click **Refresh Skill…**, confirm, then restart the agent. This uses the selected CLI's packaged skill; there is no second app-specific skill. It requires `ytmd skill --status` support; early v0.7 builds lack it, and the app detects this rather than trusting the version string.
4. Select a saved video and click **Use with Agent…** (⇧⌘A), or use a chapter's action / a passage's context menu. Choose the goal, describe your task, and copy the request into your agent.
5. The agent uses the existing CLI's `read`, `context`, `bundle`, and `verify` workflows. The request explicitly prefixes every command with `env YTMD_DIR='the app library'`, so a custom app folder does not accidentally send the agent to another library. Global settings are not changed.
6. Inspect YouTube citations or local evidence links from the answer. Returning to the app refreshes the library so CLI additions appear.

Requests contain source IDs, scope, and your intent—not captions. The app does not launch an agent or run a model. Pasting into an agent authorizes that agent to read the selected local sources; its own model/provider privacy rules still apply. Multi-video requests are limited to the selected sources, not the whole library. If a skill is missing, the request asks the agent to explain setup and obtain permission first.

Local links navigate within the **current app library**. They do not share captions, encode a library path, verify quotes, or authorize fetching/writes. If a video is not saved in that library, the app reports the failure rather than downloading it. Unknown parameters, malformed IDs, and invalid timestamps are rejected. Links show the currently saved track; they are not immutable source snapshots. The built bundle registers the `ytmd` URL scheme; launch the app once before testing it with `open 'ytmd://video/VIDEO_ID?t=754'`.

## Library compatibility and safety

The default library is `~/ytmd`, or `YTMD_DIR` when supplied to the app process. Browsing opens SQLite read-only. Import, export, and deletion deliberately write to the chosen library. Schema 2 is shared with the Python CLI; new libraries are created in the same format, schema 1 gets an additive chapters migration on writes, and legacy schema 0 libraries require migration by the Python CLI first. Newer schemas are refused.

SQLite is canonical; Markdown is a generated view. Existing saved videos are reused rather than automatically fetched again. Removing a video deletes its captions and generated Markdown after confirmation.

Captions must be available: there is no audio download or transcription fallback. Browser-cookie access is opt-in per import. Source text is untrusted data; captions may be inaccurate or incomplete. This app retrieves evidence, not AI answers.

**Back up your library before testing write operations.** Local caption-file replacement and bulk Markdown regeneration require confirmation. Playlist imports stop subsequent requests after rate limiting/interruption. **Stop After Current** preserves completed imports and skips remaining videos; it does not kill an in-flight yt-dlp request.

## Verification

```sh
make test
make parity CLI=/path/to/ytmd
# Optional real-CLI handoff check; writes only a temporary synthetic library:
YTMD_TEST_CLI=/path/to/ytmd make integration
```

`make test` runs 35 Rust unit tests, offline Inbox checks (ID parsing, JSON import, feed parsing, safe links, and the seven-day window, without the network), and 34 Swift integration checks (brief parsing, quote verification, truncation, the brief store, agent process failures and cancellation, handoff scopes, multi-source limits, shell quoting, CLI diagnostics/skill argv, process time/output limits, safe deep links, bundled CLI discovery, the Python 3.9 gate, and CLI setup in a temporary home). No XCTest or full Xcode required; setup checks never touch your real home directory.

The initial read-only compatibility run compared 197 values across a private local library of 12 videos: metadata, chapters, all sequential passages, freshly generated Markdown, search ranking/context, and section previews matched the Python CLI. That private library and screenshots are not included here.

`tests/parity.py` requires the Python ytmd CLI and a saved library. It follows read cursors and exports comparison Markdown to a temporary directory; it does not intentionally change a schema-2 library. Older libraries may be migrated by the Python CLI.

## Known limitations

- Live YouTube imports have not been end-to-end verified yet.
- Search-result selection and jump/highlight behavior need further UI testing.
- Import stopping is graceful: the current request completes before remaining videos are skipped.
- App-to-agent handoff uses the clipboard, not direct agent launching.
- The Python and Rust engines are still separate implementations; the Rust engine does not replace the agent CLI contracts.
- The native shell is a first pass; there are no automated SwiftUI tests yet.

## Structure

- `core/`: Rust parsing, chapters, schema-compatible SQLite storage, lexical search, yt-dlp adapter, Markdown, JSON/C ABI, tests, and debug CLI.
- `app/`: SwiftUI app, models, background engine bridge, settings, C header, and a Foundation-only `YtmdIntegration` module for handoffs, links, and CLI setup.
- `app/Tests/`: command-line Swift integration checks.
- `scripts/`: app-bundle builder (copies the repo's `ytmd`, `SKILL.md` and `LICENSE` into the bundle) and deterministic icon generator.
- `tests/parity.py`: Python CLI compatibility checks.

The original Python CLI remains available for its agent-facing budgeted reads, evidence bundles, and verification workflows. This native app does not implement all those CLI contracts.

MIT licensed. Caption parsing and library behavior are derived from Geet Khosla's MIT-licensed [ytmd](https://github.com/gvkhosla/ytmd).
