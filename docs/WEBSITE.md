# Website development

One static site in `site/`; GitHub Pages deploys from `main`. No runtime build, model
endpoint, analytics, or third-party asset requests, except YouTube's player once
someone goes to press play and thumbnails on shared links. Everything is readable without JavaScript.

## Structure

- `site/index.html`: the home page. It opens with the 1.0 beta (one download button and a
  light/dark screenshot), then a sentence cut from three library talks, then three facts about
  the app, then the briefs library, then the CLI and skill with the setup prompt.
- `site/say/`: plays sentences shared from the app; the clips are in the link's hash, so nothing
  is stored. `site/say.js` and `site/say.css` also run the home page's demo. All three are
  written by `blood/tools/embed.sh` from `blood/web/`. YouTube's player loads only when someone
  goes to press play.
- `site/v/VIDEO_ID/index.html`: one page per library video. Each has the task, the verdict,
  the gist, the summary, who should watch, where to start, the three-step plan (labelled as our
  adaptation), the key moments with checked quotes, the chapters, and the caveats.
- `site/mac/`: holds the app screenshots. Its `index.html` only redirects to the home page.
- `site/blog/`: one article.

The home page and one-pagers are generated. Do not edit them by hand:

```bash
python3 tools/render_site.py          # writes index.html, v/*/index.html, sitemap.xml
python3 tools/render_site.py --check  # fails if committed pages are stale
```

## The library

- `examples/library.json` is the hand-written part: groups, the task, speaker and three steps
  for each video, and which video is featured.
- `examples/library-briefs.json` is generated. It holds metadata, chapters and the app's
  brief for each video.

To add or refresh a video, use a separate research library, never `~/ytmd`:

```bash
export YTMD_DIR=~/ytmd-research
ytmd add "https://www.youtube.com/watch?v=VIDEO_ID"
swift build --package-path mac/app --product BriefProbe
mac/app/.build/debug/BriefProbe VIDEO_ID claude --style deep --length detailed --save "$YTMD_DIR"
python3 tools/collect_briefs.py      # keeps only quotes found again in the captions
python3 tools/render_site.py
```

Add the thumbnail to `site/assets/videos/` at 768px wide, with its source URL in a JPEG
comment, and list it in `site/assets/videos/README.md`. Library videos need chapters.

Summaries and verdicts are the model's reading and are labelled as unverified. Quotes are
verified. Steps are ours. No popularity counts are advertised.

## Design

Warm paper (`#f7f5f0`), ink, and the logo's forest green (`#2d5038`) as the only accent.
Headlines use Instrument Serif and body text uses Inter; both are self-hosted, with their
licenses in `site/assets/`. Mono is used for timestamps, verdicts and labels. There is one
solid button per page. Cards are reserved for clickable items. Dark mode is a warm
near-black with a light-green accent, follows the system until the user chooses, and swaps
in the dark screenshot rather than filtering it.

## Checks

```bash
python3 -m unittest discover -s tests -q
python3 tools/render_site.py --check
node --check site/app.js
node --check site/theme.js
python3 -m http.server 8000 --bind 127.0.0.1 --directory site
```

Optional browser suite, using already-installed tools (never installs dependencies):

```bash
YTMD_PLAYWRIGHT_MODULE=/path/to/existing/playwright-core \
node tests/browser_site.cjs http://127.0.0.1:8000/
```

Checks 1440, 820, 390 and 320px in light and dark: AA contrast for every text/background
token pair, no horizontal overflow, every card and image, the theme-matched screenshot, copy,
the topic filter, theme persistence, local-only requests, every one-pager at 360px, and
no-JS reading. Screenshots go under the ignored `.impeccable/review/`.

## Share image

`tools/social-card.html` renders `site/assets/social.png` at 1200×630. Replace `{{BASE}}`
with the local site origin and screenshot it at that size.

Do not bump the CLI or rewrite release checksums for website-only work.
