# Changelog

## ytmd 1.0.0-beta.2 — unreleased

- **One look everywhere.** The app, shared links and the website take their colours, type, weights and corners from one file, `blood/web/tokens.css`, and share their buttons, player, verdicts and times. The app now uses Inter and ytmd's own logo.
- Verdicts read the same in the app as on the site: Watch, Skim, Skip.
- Reels: clips someone put together, played back to back (`#reel=`). The Pi Roam plugin makes them.
- Fixed: starting the good parts from the video's own button showed no caption or highlight for the first one.
- "Someone else on this" needs three shared rarer words now, so it shows less and misses less.
- **Security.** Other sites can no longer show ytmd in a frame. `--frame` names pages that may.
- Shared links have the site's header, footer and theme switch.

## ytmd 1.0.0-beta.1 — 2026-12-25

A new app, written in [Blood](https://blood-lang.org) (`blood/`). It installs beside ytmd for Mac 0.5.1 and shares its library.

- **The good parts.** A brief's key moments play back to back as one reel, each running on to a natural stop, with the transcript lighting up word by word.
- **Say it.** Type a sentence and hear it in clips of people in your library, cut from the longest pieces they really said. Swap any one voice. Copy a link that plays for anyone, at `gvkhosla.github.io/ytmd/say/`.
- **Find it.** Every time a word or phrase was said, across every video, with a supercut. Inflections match, `*` is any word, `|` is or, quotes are exact.
- **Read along.** Click any word to play from it. "Someone else on this" links passages in other videos that share its rarer words.
- **Add videos, playlists and channels** by pasting a link. New libraries can start with three popular talks.
- New saves prefer YouTube's automatic captions, which time every word, over a publisher's own.
- Briefs keep 0.5.1's prompt rules and safeguards: writers run with no tools, plugins or saved settings, and quotes must match the captions word for word.
- Not here yet: Ask, API keys, brief styles, and importing followed channels from 0.5.1.

## ytmd for Mac 0.5.1 — 2026-12-09

A bug-fix and hardening release from a full code audit. No new features.

- **Security.** Briefs and answers now run Codex and Claude Code with no tools, no hooks, no plugins and none of your own settings, in an empty folder. Before, Codex's "read-only" mode could still run shell commands while reading untrusted captions. Subscription sign-in is unchanged.
- **Crashes.** A model reply with an absurd number (`"minutes": 1e30`) or a timestamp in non-ASCII digits no longer crashes the app.
- **Data safety.**
  - Removing a video uses its exact ID only; before, a title containing that ID could remove a different video.
  - Removing a video during a library switch only touches the library it came from.
  - Two saves of the same video at once no longer overwrite each other's captions.
  - Opening a new library from several saves at the same moment no longer fails.
  - Chat history that can't be read is backed up under a unique name and never overwritten.
  - Saving a new API key no longer loses the old one if the save fails, and Remove only says "removed" once the Keychain agrees.
- **Honest quotes and timestamps.**
  - A quote with an inserted word like "[not]" no longer counts as matching the captions.
  - Briefs of long, cut-off videos and Ask answers only check quotes against what the writer was actually sent, and a quote can't join two passages that weren't next to each other.
  - Timestamp links in answers go to their own citation's exact moment and never borrow a neighbour's.
- **No stuck or leftover processes.** Every yt-dlp, Codex and Claude run gets its own process group and is ended completely on finish, cancel or timeout. A hung yt-dlp can no longer freeze library refresh. A cancelled task never starts its command.
- **App behaviour.**
  - Saves, searches and pages stay in the library they belong to after a switch.
  - YouTube's rate-limit pause can't be bypassed, and Add Video respects it.
  - Startup never rewrites a brief that already exists; every video a playlist import saves gets a brief.
  - Search never shows results from the previous query.
  - Cancelling Follow stops it, and the 12-channel limit holds.
  - Saved answers stay visible if the brief writer goes away.
  - The player falls back to Watch on YouTube on HTML5 errors, and a seek that fails is retried.
  - Reopening the app returns to the video you were reading.
  - The Inbox list selects its first row when it has keyboard focus.
- **Engine.** Older (schema 1) libraries browse again, BOM-prefixed VTT files import, malformed JSON3 timing is rejected instead of becoming 0:00, phrase search keeps repeated words, and section maps build only the requested page.
- CLI setup checks for Python before installing anything; API-key writers honour the caller's time limit.

## ytmd for Mac 0.5.0 — 2026-12-09

- **Feeds keep working when YouTube's RSS doesn't.** YouTube's channel feed endpoint returns 404/503 for hours at a time; the Inbox now falls back to yt-dlp's listing of the channel's uploads (one request, no cookies) instead of showing every channel as offline.
- **Faster saves.** Release builds bundle yt-dlp's official onedir build (`yt-dlp_macos.zip`, checksum-verified, every binary ad-hoc signed), which starts in 0.2 s instead of the ~7 s the single-file build spent unpacking itself on every run. A yt-dlp on PATH or from Homebrew is now preferred over the bundled one (fast, and you keep it current); a path set in Settings still comes first. The app warms yt-dlp once in the background at launch.
- **One yt-dlp run per save.** Metadata and the likely caption tracks come back together; the track is still chosen exactly as the CLI chooses it, with the CLI's second request as the fallback. A save of a 19-minute video went from 3.6 s to 3.0 s with Homebrew yt-dlp, and from 5.0 s to 4.0 s with the bundled one.
- **More at once.** Up to four saves and three briefs run in parallel, and a save never waits for another video's brief. Channel feeds are fetched concurrently, and engine calls, brief files and Keychain checks stay off the main thread.
- **Quicker briefs.** A compact prompt (`[m:ss] text` per passage, short instructions), Codex with low reasoning effort and Claude Code with `--effort low`: on a 19-minute video, Codex 30 s → 27 s and Claude Code 20 s → 13 s, with all quotes still verified.
- **Loading states that say what's happening.** Rows and the video page show the current step with elapsed seconds (“Getting captions… 3s”, “Queued (2 ahead)”, “Writing brief with ChatGPT… 12s”, “Checking quotes…”); the sidebar footer reads “Saving 2 · Briefing 3 · 4 queued”. Failures are one sentence with **Try Again**. One spinner in the app, not one per row.
- **Ask about a video.** On the video page, an **Ask** panel under the moments (⌘L) answers questions from the saved captions only, using the same writer as briefs (ChatGPT, Claude, Pi, or an API key). It offers three starter questions from the brief's moments. Every claim gets a green timestamp; quotes are checked against the captions, timestamps snap to the passage that says them, close paraphrases are marked **Paraphrased**, and invented ones are dropped. Click a time to play there; ⌥-click opens YouTube. Long videos send only the passages that match the question. Claude Code answers stream in as they're written; ChatGPT shows “Asking ChatGPT… 6s” with **Stop**. History is saved in `<library>/chats/VIDEO_ID.json`. `AskProbe` asks from the command line.
- **Brief styles.** Choose what briefs focus on: **Quick verdict** (gist and 3 moments), **Key takeaways** (default), **Deep notes** (more moments, arguments and caveats) or **Learn it** (ideas explained, what to know first, what to rewatch), a length (Short / Normal / Detailed), and an optional “What I care about” note. The style only changes a short Reader section of the prompt; the JSON format and quote checks are unchanged. The note is cleaned and capped at 400 characters and kept inside a marked block. Each brief records its style (older briefs still load) and shows it in its footer.
- **First-launch setup.** Three short, skippable steps: pick a style, choose ChatGPT or Claude (with live sign-in state, Sign In… / Install…, or an API key; or digest without briefs), and follow suggested channels or paste a handle. Return continues, Esc skips. Shown once; **Settings → Briefs → Run Setup Again** reopens it. Existing users with channels or videos don't see it.
- **Setup you can see.** The sidebar footer says **Briefs: ChatGPT · Key takeaways** (or “not set up”); click it to see what runs where and change it. Settings has a new **Style** section.
- **Change style from a video.** The brief header has a **Style** menu (styles, length, Edit What I Care About…) and **Rewrite Brief** / **Rewrite as …**, which re-briefs through the queue with progress shown above the current brief.
- `BriefProbe` accepts `--style`, `--length`, `--care` and `--prompt`.

## ytmd for Mac 0.4.0 — 2026-12-08

The app now does one job: follow up to 12 channels, get a daily digest with a verdict (Watch / Skim from a timestamp / Skip) and gist for each new upload, and open a video to read its brief and watch from the key moment.

- **Simpler app.** Removed the apply-to-a-repo decision flow and its status strip, the Use with Agent sheet (modes, chapter/time scopes, multi-video selection), the Executor integration, in-app caption-file import, Markdown export/copy/reveal, Import List… in the Follow sheet, and most Settings rows. One action remains for agents: **Copy for Your Agent** (⇧⌘A) copies a request for one video, shown only once the CLI and skill are set up. Settings is now Briefs, Library and a closed Advanced section. Local caption files are imported with `ytmd import`.
- **API-key briefs.** No coding agent? Paste an Anthropic or OpenAI API key in Settings → Briefs. Keys live in the macOS Keychain; the same prompt and quote checks are used as for agent briefs. Automatic falls back to a saved key when no agent can write.
- **Briefs with your ChatGPT or Claude subscription.** Settings → Briefs now offers **ChatGPT** (via Codex) and **Claude** (via Claude Code), with each one's sign-in state and one action: **Sign In…** opens Terminal running the CLI's own login, or a link installs it. ytmd never handles your sign-in or tokens. Automatic prefers a subscription, then another installed agent, then an API key. Pi and API keys moved under *Other ways to write briefs*; API briefs now default to `claude-sonnet-5-5` and `gpt-6.2-sol`. A signed-out CLI brief says which one to sign in to.
- **Bundled yt-dlp.** Release builds include a checksum-verified official `yt-dlp_macos` (The Unlicense). The app uses a path set in Settings first, then the bundled copy, then PATH. It does not update yt-dlp itself.
- **First run.** The empty Inbox offers four suggested channels to follow in one click and starts briefs for a new channel straight away. Without a brief writer, the Inbox header says **Briefs aren’t set up** with a link, Settings shows both API-key fields, and save buttons read **Save**; saving a key starts briefing at once. CLI & skill setup is no longer a launch sheet; after the first brief, people with a coding agent get one dismissible note with a **Set Up…** button.
- **Honest offline and refresh.** ⌘R refreshes channel feeds as well as the library, and returning to the app re-checks feeds after 30 minutes. Offline, the Inbox says it couldn’t reach YouTube instead of “caught up”, and channels keep their names. Automatic saves that fail for a temporary reason are retried. Errors no longer show raw codes or CLI commands; a missing yt-dlp offers **Open Settings…**.
- **Keychain.** API keys are read off the main thread, so a macOS access prompt can’t freeze the window; a denied prompt is explained on the brief. Saving over a key left by an older build updates it in place.
- **Keyboard.** ⌘S saves the open feed video, ⌘[ goes back.

## Unreleased

- `export [directory] --video ID`: export or repair just one saved video's Markdown. URLs and unambiguous titles work too; without the filter, whole-library export is unchanged.
- Malformed JSON3/VTT timestamps consistently report `invalid_captions`. Reject boolean timestamps and durations shorter than the caption timeline before replacing a saved track; round fractional durations up instead of truncating them.

- Document Homebrew tap trust. `brew tap gvkhosla/ytmd` without `brew trust` fails with `Invalid formula` on current Homebrew; the checksummed installer is the supported first-success path.
- `ytmd skill --agent all`: install the packaged skill from this CLI copy (Pi/Codex and Claude). `--status` reports without writing. No PATH edits, network fetch, or extra installer script.
- `ytmd skill --project DIRECTORY`: place reviewable skill files inside a repository so collaborators' agents can discover them. Existing differing files are preserved unless `--force` is explicit.
- `doctor` reports each PATH copy's version and warns `stale_path_copy` when bare `ytmd` is an older script than this process.

## 0.7.0

- Optional `pipx install git+https://github.com/gvkhosla/ytmd.git` for the CLI only. The pinned installer is still the way to install the agent skill.
- macOS first-success path: `brew tap gvkhosla/ytmd https://github.com/gvkhosla/ytmd` then `brew install ytmd`. Formula pins tag v0.7.0; `--HEAD` still tracks main. Agent skill remains a separate `install.sh --agent` step.
- 60-second demo script in `docs/demo.md`.
- `captions_unavailable` (and the JSON error envelope) include `next` follow-ups for `import` and asking before `--cookies-from-browser`. Still no Whisper or paid transcription fallback.
- `ytmd add PLAYLIST --limit 10` expands playlist and channel URLs into individual videos (default 10, max 25) and then uses the existing batch saver. Watch URLs with `list=` stay single-video.

## 0.6.0

- `map ID`: chapter map, or deterministic 5-minute time sections when a video has no chapters, with shared preview budgets and executable read commands.
- `bundle ID ID --query WORDS`: explicit multi-video lexical evidence bundles, fair source budgets, stable evidence references, and optional atomic `--out` files.
- `verify FILE`: source-text verification of saved bundles and optional exact quotes. Distinguishes missing, stale, mismatched, and unverified quotes.
- `import FILE --video ID`: save local VTT, JSON3, or SRT captions without a network fetch. User-supplied provenance; existing tracks require `--force`.
- Additive `id`/`ref` on `read` and `context` evidence. No database migration; schema 2 unchanged.
- Agent skill routes multi-video research, resume-from-file, and quote verification. Retrieval still does not score model answers.

## 0.5.0

- Goal-aware agent skill: help users understand, learn, or apply ideas at task-appropriate depth, with source claims separated from adaptations.
- `read ID`: budgeted chapter/time-range/sequential reads, numbered chapters, exact text-offset continuation cursors, snapshot-change detection, returned ranges, and explicit omissions. Oversized passages paginate without dropping text.
- `context ID --query WORDS`: multi-query lexical evidence bundles with deduplicated excerpts, source metadata/outline/provenance, query-hit navigation, budgets, and honest omissions.
- Excerpt budgets count Unicode characters in text only, not metadata or model tokens. Partial excerpts retain original passage timestamps. Existing get/show behavior is unchanged; no schema migration or added dependencies.
- Five synthetic task evaluations check retrieval, quote fidelity, citations, and budgets; a separate rubric and authored examples cover agent-answer quality without claiming unrun model scores.
- Outcome-led site/README, three complete workflows, structured software metadata, sitemap, and a discovery plan. No analytics or external promotional submissions.

## 0.4.8

- Search with context merges overlapping or touching windows from the same video. Keep the best hit's fields unchanged and include all selected citations in `matches` for merged groups; repeated speech is preserved.
- Add `search --diverse` to select hits round-robin across videos in best-hit order. Relevance ranking remains the default; video/channel filters still apply.
- `-n` limits selected matches before merging, so output can contain fewer windows. Search without context keeps the individual-hit shape.

## 0.4.7

- `doctor` reports the resolved running CLI path and ytmd installations in PATH order, warning about distinct installations.
- Report yt-dlp version/release age using a bounded local version command; warn after 90 days or when the age cannot be determined.
- Warnings are advisory: no network health checks, automatic updates, PATH edits, or changes to the library. Existing required-dependency exit behavior is unchanged.

## 0.4.6

- Batch `add` reports every input in order, preserving successful saves when another video fails. JSON returns an array with per-input errors and exits 1 on any failure; single-video behavior is unchanged.
- Stop batch processing after a rate limit or interruption and mark remaining inputs as skipped, without further requests.
- Human output streams successes to stdout and failures/skips to stderr.

## 0.4.5

- Do not classify missing metadata or placeholder-like titles alone as unavailable videos; allow live and caption-bearing metadata through.
- Search suggests a bounded `show --from … --to …` window, including the top hit and requested context. JSON output is unchanged.

## 0.4.4

- Classify deleted and missing videos as `video_unavailable` instead of `captions_unavailable`.

## 0.4.3

- `ytmd search` prints `Next: ytmd show ID --from MM:SS` so a hit becomes a read.

## 0.4.2

- `ytmd list` shows caption language next to duration (`en · 12:04`).

## 0.4.1

- `ytmd add URL [URL ...]` saves several videos in one command. Single-URL `--json` shape is unchanged.
- `ytmd search --channel NAME` restricts hits to that exact channel.

## 0.4.0

- `info VIDEO`: metadata and chapter outline without dumping the transcript.
- Parse chapters from YouTube/yt-dlp metadata or description timestamps; include them in add/get/show JSON and markdown.
- `search --match phrase`: require query words to appear adjacently.
- `list --json` includes `uploaded_at` and `ingested_at`; add/get JSON includes `duration_s`.
- Warn before printing a long transcript without a time window.
- Existing libraries gain chapters from saved descriptions (schema 2).

## 0.3.0

- `get URL`: save once and read in one command, with time-window and JSON support.
- `get/show --plain`: clean transcript text for copying or piping.
- `search --context SECONDS`: surrounding captions, with original match fields preserved.
- `search --match any`: broader keyword retrieval without embeddings.
- Filter saved videos by title/channel/ID and paginate with `list --limit --offset`.
- Explicit language mismatch errors for cached tracks; per-command `help`.
- Shorter, task-oriented site with copyable commands and static macOS/Linux instructions.
- Plain-text `llms.txt` for agents, linked from the site and agent skill.
- No database migration or added runtime dependencies from v0.2.

## 0.2.0

- Preserve raw caption payloads and original cue timing in SQLite.
- Keep multiline VTT captions, technical angle-bracket notation, and repeated speech.
- Determine manual/automatic provenance from metadata; download exactly one caption track.
- Search timestamped passages; read time windows with `show --from --to`.
- Link results and markdown timestamps directly to YouTube.
- Back up and migrate v0.1 databases; label imported timing/provenance honestly.
- Idempotent ingestion, atomic markdown replacement, and export repair.
- Strict YouTube URL validation, no user yt-dlp config hooks, explicit browser-cookie consent.
- Standard argument parsing, consistent JSON/error output, dependency diagnostics.
- Pinned installer with payload checksums, portable agent skill, offline tests and CI.

## 0.1.0

Initial single-file CLI: captions via yt-dlp, SQLite FTS5, markdown exports, agent skill.
