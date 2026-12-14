# One ytmd: headless, Mac, iOS and web on one engine

Goal: one product, four ways in. Every surface runs the same Rust engine (`core/`), reads the
same library format, and writes the same brief JSON, so a brief made anywhere looks and checks
the same everywhere.

```
                 core/  (Rust: captions, library, search, map, quote checks, brief format)
        ┌──────────────┬───────────────┬────────────────┬──────────────────┐
   ytmd CLI       ytmd for Mac      ytmd for iOS      website / web reader
   (headless,     (SwiftUI,         (SwiftUI, reads   (static pages from
    agents, CI)    links core)       synced briefs)    published briefs)
```

## What exists today (2026-12-14)

- `core/`: 4,800 lines of Rust. Saves captions with yt-dlp, keeps the SQLite FTS5 library, does
  search, map, markdown export. 50 tests. Matches the Python CLI exactly (`mac/tests/parity.py`:
  407 values across 27 videos identical).
- `ytmd`: the Python CLI, 2,156 lines, 19 commands. The skill and agents use it.
- `mac/`: the SwiftUI app. Links `core/`; writes briefs and answers questions in Swift
  (`mac/app/Sources/YtmdIntegration`), through Codex, Claude Code, Pi or an API key.
- `site/`: static site on GitHub Pages, generated from `examples/library*.json`.

## Hard limits that shape the plan

- **Captions need yt-dlp, and yt-dlp needs a computer.** iOS can't run it, and browsers can't
  fetch YouTube captions (no CORS). So iOS and web read briefs made elsewhere: by your Mac, by
  the CLI, or later by a server you run.
- **Subscription brief writing only works where Codex or Claude Code runs**, which is a Mac or
  Linux machine. iOS or a server would need an API key and per-brief cost.
- **YouTube blocks many cloud IPs.** A hosted "paste a link" service is the riskiest piece and
  comes last.

## Phases

### 0. One engine folder. Done
`mac/core` → `core/`. Mac app, tests and CI updated. Parity still identical.

### 1. `ytmd` CLI in Rust, replacing the Python script
- New binary `ytmd` in `core/` (keep `ytmd-core` as the JSON debug tool).
- Port every command with the same flags, text output, `--json` output, error codes and exit
  codes. Engine-backed first (add, get, show, search, map, info, list, export, rm, import,
  doctor, path), then read, context, bundle, verify, skill, discover, digest.
- Proof: the 224 Python tests call the script's functions in-process and mock the network, so
  they can't test a binary. Instead, add a black-box conformance suite (`tests/conformance/`):
  each case is a command line run against an offline fixture library (captions brought in with
  `ytmd import`, no network), and the Rust and Python outputs (stdout, stderr, exit code, files
  written) must match. Also extend `parity.py` to every command on a real library. The Python
  script retires only when both pass.
- Ship: universal macOS binary, Linux x86_64/arm64 binaries, Homebrew tap
  (`gvkhosla/homebrew-ytmd`), `curl | sh` installer with checksums, release CI on tag. yt-dlp
  stays an external dependency the installer and `ytmd doctor` handle.

### 2. Briefs in the engine
- Move the brief prompt, styles, reply parsing and quote checking from Swift into `core/`
  (`brief` module), with the Swift code calling it. Keep the JSON format the site already uses.
- `ytmd brief URL [--writer claude|codex|pi|api] [--style …]` writes a brief headlessly through
  the same writers the Mac app uses. `ytmd ask VIDEO "question"` likewise.
- `ytmd brief … --html` writes the same one-pager the website shows, so anyone can share one.
- `tools/render_site.py` renders from that format, so one-pager HTML has one source.

### 3. Publishing and the shared library
- `ytmd publish VIDEO` (you only): adds a brief to `examples/`, renders, opens a commit or PR.
  Covers "add a link, get a shareable brief that lands on the site".
- Optional phone path: open a GitHub issue with a link; your Mac (or a runner) picks it up.

### 4. iOS: a reader first
- SwiftUI app sharing the Mac app's views where possible, linking `core/` built for iOS.
- Reads briefs synced from the Mac through iCloud Drive (the library's `briefs/` folder, plus a
  small read-only index). Watch from the key moment, search, Ask with an API key.
- No caption download on the phone. "Save this video" from the share sheet queues it for the
  Mac.

### 5. Web: the reader on the site
- The site already shows briefs. Add a page that opens any brief JSON (a shared link or a local
  file) and renders it client-side, built from the same template.
- A hosted brief service (paste a link on the site) is a separate decision: it needs a server,
  an API key, abuse limits, and a plan for YouTube blocking cloud IPs.

## Order and proof per phase

| Phase | Done when |
|---|---|
| 1 | The conformance suite and parity pass against the Rust `ytmd`; `brew install gvkhosla/ytmd/ytmd` and the curl installer work on a clean Mac and Linux; skill unchanged. |
| 2 | `ytmd brief URL` from a terminal gives the same JSON as the Mac app, and quote checks agree. |
| 3 | `ytmd publish` puts a new brief live on the site in one command. |
| 4 | A brief written on the Mac shows up on the phone through iCloud, offline-readable. |
| 5 | A shared brief link opens on any phone or browser without installing anything. |
