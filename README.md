# ytmd

**Skip to the good part.**

ytmd tells you which YouTube talks are worth watching, plays the parts that matter back to back, and finds every time anyone said anything.

- **The good parts.** Each brief picks the moments that carry a talk. Play them as one reel: 39 minutes of Karpathy in 3. Every quote is checked word for word against the captions; interpretations aren't.
- **Say it.** Type any sentence and hear it in clips of people really saying it. Copy a link and it plays for anyone. [Hear one](https://gvkhosla.github.io/ytmd/#say).
- **Find it.** Type a word and see every time it was said across your library. Press play for a supercut.
- **Follow channels.** New uploads from up to 12 channels, each with a verdict and a one-line gist.

**[Download the 1.0 beta for Mac](https://github.com/gvkhosla/ytmd/releases/tag/v1.0.0-beta.1)** · [Website and 30 example briefs](https://gvkhosla.github.io/ytmd/) · [Source and build](blood/README.md)

**Requirements:** macOS 15+ on Apple silicon. Briefs use your own Claude Code, Codex or Pi, signed in with their own login; everything else works without one. yt-dlp is bundled. Videos need captions, and playing them needs a connection: ytmd never downloads audio or video.

The build is ad-hoc signed and **not notarized**. If macOS blocks it, open **System Settings → Privacy & Security** and choose **Open Anyway**.

No account. Captions and briefs stay in `~/ytmd` on your Mac. A brief is a model's reading of the captions: quotes are verified, conclusions are not.

### 1.0 is a beta, written in Blood

The 1.0 app is a rewrite in [Blood](https://blood-lang.org), a language that is itself pre-alpha. It installs beside the stable app, shares its library, and only changes that library through the system's own SQLite. It doesn't have these yet: questions about a video (Ask), API keys, brief styles, and channels you follow in the stable app, which you'd follow again.

**[ytmd for Mac 0.5.1](https://github.com/gvkhosla/ytmd/releases/latest)** (macOS 14+) stays the stable release and has them all. [Its source](mac/README.md).

## Use it from your coding agent (CLI + skill)

`ytmd` is also a Python CLI and agent skill that give Pi, Codex or Claude Code timestamped evidence from saved videos. They use the same library as the app, and the stable app can set them up from **Settings → Advanced**.

### Install

On macOS with [Homebrew](https://brew.sh/), the checksummed installer adds the CLI and the skill:

```bash
brew install python yt-dlp
export PATH="$HOME/.local/bin:$PATH"
curl -fsSL https://raw.githubusercontent.com/gvkhosla/ytmd/v0.7.0/install.sh -o /tmp/install-ytmd.sh
sh /tmp/install-ytmd.sh --agent all
ytmd doctor
```

[Inspect the installer](https://github.com/gvkhosla/ytmd/blob/v0.7.0/install.sh) first. It verifies pinned release checksums, installs into `~/.local/bin`, and makes no sudo or shell-profile changes. Restart your agent to discover the skill.

Linux, Homebrew, pipx and project-local installs, the evidence workflow, every command, and the safety notes are in **[docs/cli.md](docs/cli.md)**.

MIT licensed. [Changelog](CHANGELOG.md) · [Agent guide](https://gvkhosla.github.io/ytmd/llms.txt) · [Product path](docs/product-path.md)
