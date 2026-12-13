# ytmd for Mac

**Know what's worth watching.**

Follow up to 12 YouTube channels and get a quiet daily digest of their new uploads, each with a verdict and a one-line gist.

- **A digest, not a feed.** New uploads land in the Inbox marked **Watch**, **Skim from 16:55**, or **Skip**, with a gist and how many minutes are worth your time.
- **Briefs you can check.** Each brief gives the argument, where to start and the key moments. Every quote is checked word for word against the captions; interpretations aren't.
- **Watch the part that matters.** Open a video to read its brief and play it from the key moment in the app. The transcript follows along.
- **Ask about a video.** Ask a question and get an answer from the captions, with a timestamp on every claim.

See what a brief looks like: the [website](https://gvkhosla.github.io/ytmd/) has one-pagers for 30 popular talks on AI, building and companies, written by the app.

**[Download ytmd for Mac](https://github.com/gvkhosla/ytmd/releases/latest)** (`ytmd-mac-arm64.zip`) · [Website and 30 example briefs](https://gvkhosla.github.io/ytmd/) · [Source and build](mac/README.md)

**Requirements:** macOS 14+ on Apple silicon. Briefs work with your ChatGPT or Claude subscription (through Codex or Claude Code, signed in with their own login); an Anthropic or OpenAI API key, kept in the macOS Keychain, or Pi also works. yt-dlp is bundled. Videos need captions; ytmd never downloads audio or transcribes.

The build is ad-hoc signed and **not notarized**. If macOS blocks it, right-click the app, choose **Open**, then confirm.

No account and no Google sign-in. Captions and briefs stay in `~/ytmd` on your Mac. A brief is a model's reading of the captions: quotes are verified, conclusions are not.

## Use it from your coding agent (CLI + skill)

The app is built on `ytmd`, a Python CLI and agent skill that give Pi, Codex or Claude Code timestamped evidence from saved videos. The app bundles both and can set them up from **Settings → Advanced**.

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
