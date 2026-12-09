# ytmd for Mac

Know what’s worth watching. Follow the YouTube channels you learn from, save a video in one click, and your ChatGPT or Claude subscription (through Codex or Claude Code) writes a brief: the argument, where to start, and the key moments, each linked to the second it’s said. Every quote in a brief is checked word for word against the saved captions. SwiftUI, Rust, and SQLite with FTS5. No ytmd account; an Anthropic or OpenAI API key works as a fallback.

**[Download the Mac preview](https://github.com/gvkhosla/ytmd/releases)** · macOS 14+ · Apple silicon · ad-hoc signed, not notarized. If macOS blocks it, right-click the app and choose Open, or build from source.

One download gives you the app, plus the `ytmd` CLI and its agent skill as an optional extra for Pi, Claude Code and Codex; see [Use the app and skill together](#use-the-app-and-skill-together).

## First run

The first launch opens a three-step setup sheet (Return continues, Esc skips; it never appears again, and **Settings → Briefs → Run Setup Again** reopens it):

- **What do you want from videos?** Pick a brief style and, optionally, write what you care about.
- **Who writes your briefs?** ChatGPT (via Codex) and Claude (via Claude Code), each with its live sign-in state and **Sign In…** or **Install…**, plus *Use an API key instead*. Without one, the button reads **Continue Without Briefs**.
- **Follow a few channels.** The suggested channels as checkboxes, or paste an @handle. **Finish** opens the Inbox and starts filling it.

People upgrading with channels or saved videos skip it. After that:

1. **Follow a channel.** The empty Inbox has one button, **Follow a Channel…** (also in the sidebar, ⇧⌘N): paste an `@handle`, a channel link, or a link to any of its videos. Or click one of the suggested channels under it (Fireship, 3Blue1Brown, Andrej Karpathy, Lex Clips) to follow it at once. Up to 12 channels. Feeds are public RSS; no cookies or login are sent. Nothing else needs installing: release builds carry their own yt-dlp. If nothing on the Mac can write briefs yet, the empty Inbox says “Sign in with ChatGPT or Claude in Settings to get briefs.” with one button to Settings.
2. **Read the digest.** New uploads land in the Inbox. ytmd saves their captions (with yt-dlp) and asks your agent (or API key) for a brief in the background, so each row gets a verdict (**Watch**, **Skim from 16:55**, or **Skip**) and a one-line gist. Hover a video and click **Save & Brief** (or open it and press ⌘S) to do it by hand. An automatic save that fails for a temporary reason (offline, rate limit) is retried at the next refresh.
3. **Open a video.** Read the brief, then watch from the key moment in the in-app player. Click any timestamp to seek; the transcript beside it follows the playhead.
4. **Search.** Type in the toolbar to search titles and every saved caption at once.

### How briefs work

Works with your ChatGPT or Claude subscription (through Codex or Claude Code). ytmd builds one prompt from the saved captions (up to about 45,000 tokens; longer videos are cut and the brief says so) and sends it to the writer chosen in **Settings → Briefs**:

- **ChatGPT** (via Codex) or **Claude** (via Claude Code). The prompt goes on stdin to the official CLI, with tools disabled and nothing persisted, so the brief uses the plan that CLI is signed in with. ytmd never signs in to your account and never reads, copies, or stores the CLI's tokens. Settings → Briefs shows each one's state, from `codex login status` and `claude auth status`: signed in with your subscription, signed in with an API key, not signed in (with **Sign In…**, which opens Terminal running the CLI's own `codex login` or `claude auth login --claudeai`), or not installed (with a link to install it). The state is checked at launch, when the app becomes active, when Settings opens, and after a brief fails as signed out; not before every brief.
- **Other ways**, folded under *Other ways to write briefs*: **Pi**, if installed, and an **API key** (Anthropic or OpenAI). A key is stored in the macOS Keychain (generic password, service `ytmd`), never in preferences or files. The same prompt is sent over HTTPS to the Messages API (`claude-sonnet-5-5`) or Chat Completions (`gpt-6.2-sol`), billed to your key, so the captions of each video you brief go to that provider. Requests time out after 3 minutes and cap output tokens; a rejected key (401/403), a rate limit or empty balance (429), and network failures each get a plain message, and the key never appears in errors. Models are constants in `BriefAPI.swift`.

**Automatic** uses a CLI signed in with a ChatGPT or Claude subscription first (ChatGPT before Claude), then any other installed agent that isn't signed out (Pi, or a CLI signed in with an API key), then a saved API key (Anthropic before OpenAI). With none, the Inbox still works without briefs. If a CLI brief fails because it is signed out, the brief says “Sign in to ChatGPT in Settings → Briefs.” (or Claude).

The prompt is compact: one transcript line per passage as `[m:ss] text`, and short instructions. Codex runs with `-c model_reasoning_effort=low` and Claude Code with `--effort low`; a brief is reading, not problem solving. On a 19-minute video (43 passages) that took a Codex brief from 30 s to 27 s and a Claude Code brief from 20 s to 13 s.

While a video is being saved or briefed, its Inbox row and its page say which step it is on, with elapsed seconds: **Getting captions… 3s**, **Queued (2 ahead)**, **Writing brief with ChatGPT… 12s**, **Checking quotes…**. The sidebar footer sums it up (**Saving 2 · Briefing 3 · 4 queued**) with the app's one spinner. A failure is one sentence on the row with **Try Again**. Opening a video shows the player at once; the brief fills in when it arrives.

### Brief styles

Every brief is written in a style, set in the setup sheet, in **Settings → Briefs → Style**, from the sidebar's **Briefs: ChatGPT · Key takeaways** line, or from the **New briefs: …** menu on a video's brief:

| Style | What it asks for |
| --- | --- |
| **Quick verdict** | The gist and exactly 3 moments, terse; leans towards Skip unless the video clearly adds more. |
| **Key takeaways** (default) | 4–7 practical, usable points. |
| **Deep notes** | 7–10 moments covering the arguments, the evidence for each, and weak spots as caveats. |
| **Learn it** | 5–8 concepts explained plainly, what to know first, and what is worth rewatching. |

**Length** (Short / Normal / Detailed) sets the word limits: summary 35 / 60 / 100 words, each moment 20 / 35 / 60 words. **What I care about** is a short note in your words (“I build iOS apps; skip hype; flag anything about pricing”) that steers emphasis, caveats and the verdict. It is cleaned before use (control characters and line breaks removed, capped at 400 characters) and placed inside a marked block, after the rule that the transcript is untrusted and before the reply format, so it can't change the JSON the app expects. The style changes only a short *Reader* section of the prompt; the reply format and the quote checks are the same for every style.

The style is stored in UserDefaults (`briefStyle.preset`, `briefStyle.length`, `briefStyle.careAbout`; nothing secret). Changing it asks nothing: new briefs use it, and existing briefs keep theirs. Each brief records its style in its JSON (`"style"`), shown in its footer (“Written by ChatGPT from the saved captions · Deep notes · 2 hr ago”); briefs written before 0.5.0 have none and still load. On a video page, **Rewrite Brief** (or **Rewrite as Deep notes** when the chosen style differs) re-briefs that video through the normal queue, showing progress above the current brief until the new one replaces it.

The sidebar footer always says how briefs are set up. Clicking it explains what runs where: captions are saved from YouTube with yt-dlp on your Mac; the chosen app (or API key) reads them and writes the brief; captions and briefs stay in the library folder. It has a style picker, **Run Setup Again** and **Open Settings**.

Either way the reply is JSON; ytmd then checks each quote against the captions, snaps each timestamp to a real passage, and marks unmatched quotes as **Paraphrased**. Briefs are stored as JSON in `<library>/briefs/VIDEO_ID.json`, with the writer's name. A brief is the model's interpretation: quotes are verified, conclusions are not.

`swift run --package-path app BriefProbe VIDEO_ID [pi|claude|codex] [--save ~/ytmd] [--style quick|takeaways|deep|learn] [--length short|normal|detailed] [--care "TEXT"] [--prompt]` writes a brief from the command line through the same code path; `--prompt` prints the prompt without running an agent.

### Ask about a video

On a video page, **Ask** sits in the right column under the moments (⌘L focuses it). Type a question, or click one of three starters made from the brief's moment titles (no extra model call). The same writer as briefs answers it, from the saved captions only:

- Videos that fit the brief budget send the whole transcript as `[m:ss] text` lines. Longer ones send only the passages the library's full-text search finds for the question's words, each with two neighbours on either side (about 6,000 tokens), and the answer says it came "from the parts that match your question". An answer the captions don't cover is labelled **Not covered in this video**; one whose quotes all failed the check says no quotes could be checked.
- The writer must answer only from the transcript, say plainly when it isn't covered, and cite every claim with `[m:ss]` and a short verbatim quote. ytmd checks each quote against the captions like a brief's: a quote found word for word is snapped to the passage that says it; one that isn't is kept as **Paraphrased** at the passage sharing most of its words (at least 60%), or dropped. Timestamps in the answer are rewritten to match, so every green time points at a real passage. Click one to play from there in the app; ⌥-click opens YouTube.
- Progress reads “Reading the transcript…”, then “Asking ChatGPT… 6s”, with **Stop**. Claude Code streams the answer as it is written (`--output-format stream-json`); `codex exec` reports only the finished message, so ChatGPT answers arrive whole. Questions and briefs both run with low reasoning effort (Codex `-c model_reasoning_effort=low`, Claude Code `--effort low`).
- The last two questions and answers go with each new question, so follow-ups work. History is stored as JSON in `<library>/chats/VIDEO_ID.json`; **Clear** removes it after asking, and removing a video removes it too (and stops a question or brief still running for it). A chat file that can't be read is moved aside as `VIDEO_ID.json.unreadable-DATE`, never overwritten.

With nothing to write answers, Ask says “Sign in with ChatGPT or Claude in Settings to ask about videos.” with an **Open Settings** button.

`swift run --package-path app AskProbe VIDEO_ID "QUESTION" [pi|claude|codex]` asks from the command line through the same code path. On this Mac, Codex answered a question about a 20-minute talk (45 passages, about 21,700 characters) in 13.5 s with 7 of 7 quotes verified, and said “The transcript does not discuss Kubernetes pricing” for an off-topic question (8.4 s). Claude Code answered in 7.0 s, with its first text after 3.4 s.

## Features

- **Inbox:** a digest of the last week's uploads from up to 12 followed channels, each with a verdict and gist.
- **Library:** every saved video in the same row list; per-channel pages; follow and unfollow.
- **Add Video** (⌘N) by link, including bounded playlists and channels, through yt-dlp.
- **Video page:** in-app player, a brief with verified quotes and a suggested start, key moments, **Ask** (questions answered from the captions with checked, clickable timestamps), and a transcript that follows the playhead. Outline and Details are one click away.
- **Brief queue:** up to four saves and three briefs at a time, more queued; a save never waits for a brief; **Brief N more** for an existing library; rewrite with the chosen writer (⌥⌘B).
- Search titles and captions from the toolbar, with matches highlighted.
- **Copy Transcript**, **Open on YouTube**, and, once the CLI and skill are set up, **Copy for Your Agent** (⇧⌘A), which copies a request citing this video for your own agent.
- Keyboard: ↑/↓ or j/k and Return in lists, Space to play/pause, ⌘S save the open feed video, ⌘1/⌘2 Inbox/Library, ⌘[ back, ⌘R refresh (library and channel feeds), ⇧⌘B/⇧⌘T Brief/Transcript, ⌘L Ask, ⌥⌘B write or rewrite the brief. Returning to the app re-checks channels if the last check was more than 30 minutes ago.
- Offline, the Inbox says it couldn’t reach YouTube instead of “caught up”, and followed channels keep their names.

Settings has four parts: **Briefs** (ChatGPT or Claude, other writers, auto-brief, Run Setup Again), **Style** (style, what I care about, length), **Library** (folder), and **Advanced** (yt-dlp path, engine and CLI details, CLI & skill setup). If yt-dlp is missing or broken, its row moves out of Advanced and save errors offer **Open Settings…**.

## Build and run

Running the app needs macOS 14+; briefs need Codex signed in with ChatGPT or Claude Code signed in with Claude (or Pi, or an Anthropic or OpenAI API key). Building needs the Xcode command-line tools with Swift 5.9+ support, and a current stable Rust toolchain. yt-dlp is required only for YouTube imports, not offline reading. Release builds bundle it (see below); the app never updates it on its own.

```sh
make
open dist/ytmd.app
```

The build downloads Rust crates on first use, compiles Rust and Swift, generates an icon, and assembles an ad-hoc-signed `.app`. The engine is statically linked; Rust and Swift toolchains are **not** required to run the built app. It is not notarized, sandboxed, or packaged for the App Store. The build targets the host architecture, not a universal binary.

### yt-dlp

`make bundle` downloads the official onedir build `yt-dlp_macos.zip` from a pinned [yt-dlp release](https://github.com/yt-dlp/yt-dlp/releases) (`ytdlp_tag` in `scripts/build_app.sh`), checks it against the sha256 pinned next to the tag, unpacks it to `ytmd.app/Contents/Resources/yt-dlp/` (the `yt-dlp` launcher, its `_internal/` folder, and its licence, The Unlicense), and ad-hoc signs every binary inside so `codesign --verify --strict --deep` passes. The onedir build starts in about 0.2 s; the single-file `yt-dlp_macos` unpacked itself on every run and took about 7 s. Verified downloads are cached in `dist/.yt-dlp-cache/` and re-checked whenever they are reused. To move to a newer yt-dlp, update `ytdlp_tag` and `ytdlp_sha256` together from that release's `SHA2-256SUMS`. Control it with `YTMD_BUNDLE_YTDLP`:

- `auto` (default for release builds): bundle it, from the verified cache when present; if it can't be downloaded, build without it and print a warning.
- `required`: fail the build unless it is bundled (use for releases).
- `off` (default for `--debug`): never download, e.g. `YTMD_BUNDLE_YTDLP=off make bundle` offline.

The app looks for yt-dlp in this order: the path set in **Settings → Advanced**, then PATH and common locations such as `/opt/homebrew/bin`, `/usr/local/bin`, and `~/.local/bin` (a Homebrew yt-dlp starts fast and you keep it current), then the bundled copy. At launch the app runs `yt-dlp --version` once in the background, so a cold first run (macOS scans new binaries once) doesn't land on your first save. A save is usually one yt-dlp run: the metadata is dumped while the likely caption tracks are written, and the track is then chosen exactly as the CLI chooses it. Only if that track wasn't among them (or the combined run failed on an extra track) is the CLI's single-track request made. A rate limit is never answered with more requests: the save fails, and the app pauses saves for a minute, doubling up to 15 minutes until a save succeeds, with two saves at a time instead of four meanwhile. It always runs yt-dlp with `--ignore-config`, `--skip-download`, and the CLI's other safety flags. A bundled copy goes stale as YouTube changes; rebuild, or install yt-dlp with Homebrew.

## Use the app and skill together

The app bundles the ytmd CLI, its `SKILL.md` and `LICENSE` in `ytmd.app/Contents/Resources/cli/`. The CLI needs Python 3.9 or newer; the app runs the bundled copy with `/usr/bin/python3` (from the Xcode command-line tools) after checking its version.

1. **Set up once (optional).** Open **Settings → Advanced → Coding agents → Set Up…**, choose the detected agents and click **Set up**, or **Not now**. After your first brief, if a coding agent is installed and either no `ytmd` is on your PATH or no agent has the skill, the app mentions this once in a dismissible message with a **Set Up…** button; it never opens the sheet by itself. Setup:
   - copies the bundled CLI, skill and license to `~/Library/Application Support/ytmd/cli/` (running setup again after an app update refreshes that copy);
   - links `~/.local/bin/ytmd` to that copy, unless something the app did not create is already there, which is left alone;
   - runs `ytmd skill --agent <agent>` for each chosen agent (Pi and Codex share `~/.agents/skills/ytmd`, Claude Code uses `~/.claude/skills/ytmd`);
   - never edits shell profiles. If `~/.local/bin` is not on your terminal's PATH, it tells you the line to add.
2. **Check the CLI.** **Settings → Advanced** shows **Coding agents: Ready** or **Not set up**. When something is wrong it also shows which CLI the app uses (one on your PATH, one you chose, or the copy bundled with the app, used only when no other is found) and each agent's skill status. You can still install the CLI yourself with the [ytmd setup instructions](https://gvkhosla.github.io/ytmd/llms.txt).
3. **Copy for Your Agent.** Shown once a `ytmd` command outside the app and a skill are installed. On a saved video, choose **Copy for Your Agent** (⇧⌘A or the ⋯ menu) and paste the request into your agent. It cites this video and prefixes every command with `env YTMD_DIR='the app library'`, so a custom app folder does not send the agent to another library. Global settings are not changed.
4. Returning to the app refreshes the library so CLI additions appear.

Requests contain the video ID and library path, not captions. The app does not launch an agent with this request. Pasting it into an agent authorizes that agent to read that saved video; its own model/provider privacy rules still apply. If a skill is missing, the request asks the agent to explain setup and obtain permission first.

Local links navigate within the **current app library**. They do not share captions, encode a library path, verify quotes, or authorize fetching/writes. If a video is not saved in that library, the app reports the failure rather than downloading it. Unknown parameters, malformed IDs, and invalid timestamps are rejected. Links show the currently saved track; they are not immutable source snapshots. The built bundle registers the `ytmd` URL scheme; launch the app once before testing it with `open 'ytmd://video/VIDEO_ID?t=754'`.

## Library compatibility and safety

The default library is `~/ytmd`, or `YTMD_DIR` when supplied to the app process. Browsing opens SQLite read-only. Saving and removing videos deliberately write to the chosen library. Schema 2 is shared with the Python CLI; new libraries are created in the same format, schema 1 gets an additive chapters migration on writes, and legacy schema 0 libraries require migration by the Python CLI first. Newer schemas are refused.

SQLite is canonical; Markdown is a generated view. Existing saved videos are reused rather than automatically fetched again. Removing a video deletes its captions and generated Markdown after confirmation.

Captions must be available: there is no audio download or transcription fallback. To import a local VTT, JSON3 or SRT file, use `ytmd import` from the CLI. Browser-cookie access is opt-in per import. Source text is untrusted data; captions may be inaccurate or incomplete. This app retrieves evidence, not AI answers.

**Back up your library before testing write operations.** Playlist imports stop subsequent requests after rate limiting/interruption. **Stop After Current** preserves completed imports and skips remaining videos; it does not kill an in-flight yt-dlp request.

## Verification

```sh
make test
make parity CLI=/path/to/ytmd
# Optional real-CLI agent-request check; writes only a temporary synthetic library:
YTMD_TEST_CLI=/path/to/ytmd make integration
```

`make test` runs 38 Rust unit tests (including yt-dlp discovery order, single-run caption choice, and no extra requests after a rate limit), offline Inbox checks (ID parsing, suggested channels, feed parsing, safe links, and the seven-day window, without the network), and 55 Swift integration checks (brief parsing, bracketed and ranged brief times, whole-word and single-passage-first quote matching, chat files that fail to load moved aside, earlier answers marked untrusted in the prompt, stopping an agent launcher's child process, the compact `m:ss` prompt and low-effort agent flags, per-video stage labels and the activity summary, brief styles in the prompt (Reader section placement, point counts and word limits, bounded length), sanitising “What I care about” (control characters, delimiters, 400-character cap), style preferences in UserDefaults, briefs recording their style and older brief JSON still loading, Ask prompts within budget and retrieval for long videos, tolerant answer parsing, citation verification and snapping, streamed answers from a fake Claude Code, Ask history on disk and starter questions, ChatGPT/Claude sign-in status parsing, the automatic writer order, the Terminal sign-in command and its quoting, signed-out brief errors, API brief requests, responses, errors without key leaks and writer resolution through a fake transport, quote verification, truncation, the brief store, agent process failures and cancellation, the agent request, shell quoting, CLI diagnostics/skill argv, process time/output limits, safe deep links, bundled CLI discovery, the Python 3.9 gate, and CLI setup in a temporary home). No XCTest or full Xcode required; setup checks never touch your real home directory.

The initial read-only compatibility run compared 197 values across a private local library of 12 videos: metadata, chapters, all sequential passages, freshly generated Markdown, search ranking/context, and section previews matched the Python CLI. That private library and screenshots are not included here.

`tests/parity.py` requires the Python ytmd CLI and a saved library. It follows read cursors and exports comparison Markdown to a temporary directory; it does not intentionally change a schema-2 library. Older libraries may be migrated by the Python CLI.

## Known limitations

- Live YouTube imports have not been end-to-end verified yet.
- Search-result selection and jump/highlight behavior need further UI testing.
- Import stopping is graceful: the current request completes before remaining videos are skipped.
- **Copy for Your Agent** uses the clipboard, not direct agent launching.
- The Python and Rust engines are still separate implementations; the Rust engine does not replace the agent CLI contracts.
- The native shell is a first pass; there are no automated SwiftUI tests yet.

## Structure

- `core/`: Rust parsing, chapters, schema-compatible SQLite storage, lexical search, yt-dlp adapter, Markdown, JSON/C ABI, tests, and debug CLI.
- `app/`: SwiftUI app, models, background engine bridge, settings, C header, and a Foundation-only `YtmdIntegration` module for briefs, the agent request, links, and CLI setup.
- `app/Tests/`: command-line Swift integration checks.
- `scripts/`: app-bundle builder (copies the repo's `ytmd`, `SKILL.md` and `LICENSE` into the bundle) and deterministic icon generator.
- `tests/parity.py`: Python CLI compatibility checks.

The original Python CLI remains available for its agent-facing budgeted reads, evidence bundles, and verification workflows. This native app does not implement all those CLI contracts.

MIT licensed. Caption parsing and library behavior are derived from Geet Khosla's MIT-licensed [ytmd](https://github.com/gvkhosla/ytmd).
