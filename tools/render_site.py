#!/usr/bin/env python3
"""Render the static website from examples/library.json and examples/library-briefs.json.

    python3 tools/render_site.py           # write site/index.html, site/v/*/index.html, site/sitemap.xml
    python3 tools/render_site.py --check   # fail if the committed HTML is stale

No browser fetch, no build dependency, no JavaScript needed to read anything.
"""
from html import escape
import json
from pathlib import Path
import re
import sys

ROOT = Path(__file__).resolve().parents[1]
SITE = ROOT / 'site'
BASE = 'https://gvkhosla.github.io/ytmd/'
DOWNLOAD = 'https://github.com/gvkhosla/ytmd/releases/latest'
BETA = 'https://github.com/gvkhosla/ytmd/releases/tag/v1.0.0-beta.2'
# Three clips from talks in the library below, packed the way the app's Copy link does; see blood/web/decks.js.
SENTENCE = 'YS9In813jJ0.17ady.ua.this%20meeting%2C~We7BZVKbCVw.299e6.qt.could%20have%20been%2E~87Pm0SGTtN8.1g8sl.rt.an%20email%2E'
REPO = 'https://github.com/gvkhosla/ytmd'
ASSET_V = '2.2'
AGENT_PROMPT = ('Install ytmd using https://gvkhosla.github.io/ytmd/llms.txt. Read the instructions and installer first. '
                'Check dependencies, ask before making system changes, and install the CLI and skill for my agent. '
                'Verify with ytmd doctor.')


def e(text):
    return escape(str(text), quote=True)


def clock(seconds):
    seconds = int(seconds)
    hours, rest = divmod(seconds, 3600)
    minutes, seconds = divmod(rest, 60)
    return f'{hours}:{minutes:02}:{seconds:02}' if hours else f'{minutes}:{seconds:02}'


def length(seconds):
    minutes = round(seconds / 60)
    return f'{minutes // 60} hr {minutes % 60} min' if minutes >= 60 else f'{minutes} min'


def watch_url(vid, at=None):
    return f'https://www.youtube.com/watch?v={vid}' + (f'&amp;t={int(at)}s' if at is not None else '')


def verdict_label(brief, short=False):
    verdict, minutes, start = brief['verdict'], brief['minutes'], clock(brief['startAt'])
    if verdict == 'watch':
        return 'Watch' if short else f'Watch · {minutes} min'
    if verdict == 'skim':
        return f'Skim {start}' if short else f'Skim from {start} · worth {minutes} min'
    return 'Skip' if short else 'Skip · the brief carries it'


def load():
    lib = json.loads((ROOT / 'examples/library.json').read_text())
    briefs = json.loads((ROOT / 'examples/library-briefs.json').read_text())['videos']
    videos = []
    for video in lib['videos']:
        videos.append({**video, **briefs[video['id']]})
    return lib, videos


ICON_MOON = '<path class="theme-moon" d="M20.8 13.2A9 9 0 0 1 10.8 3.2a9 9 0 1 0 10 10Z"/>'
ICON_SUN = ('<g class="theme-sun"><circle cx="12" cy="12" r="4"/><path d="M12 2v2m0 16v2M2 12h2m16 0h2M4.9 4.9l1.4 1.4m11.4 '
            '11.4 1.4 1.4M4.9 19.1l1.4-1.4M17.7 6.3l1.4-1.4"/></g>')


def head(title, description, url, root, image=None, extra=''):
    image = image or BASE + 'assets/social.png?v=' + ASSET_V
    return f'''<!doctype html>
<html lang="en">
<head>
  <meta charset="utf-8">
  <meta name="viewport" content="width=device-width, initial-scale=1">
  <meta name="theme-color" media="(prefers-color-scheme: light)" content="#f7f5f0">
  <meta name="theme-color" media="(prefers-color-scheme: dark)" content="#141312">
  <meta name="color-scheme" content="light dark">
  <script src="{root}theme.js?v={ASSET_V}"></script>
  <title>{e(title)}</title>
  <meta name="description" content="{e(description)}">
  <link rel="canonical" href="{url}">
  <link rel="alternate" type="text/plain" title="Agent instructions" href="{root}llms.txt">
  <meta property="og:type" content="website">
  <meta property="og:title" content="{e(title)}">
  <meta property="og:description" content="{e(description)}">
  <meta property="og:url" content="{url}">
  <meta property="og:image" content="{e(image)}">
  <meta name="twitter:card" content="summary_large_image">
  <meta name="twitter:title" content="{e(title)}">
  <meta name="twitter:description" content="{e(description)}">
  <meta name="twitter:image" content="{e(image)}">
  <link rel="icon" type="image/svg+xml" href="{root}assets/favicon.svg">
  <link rel="preload" href="{root}assets/InstrumentSerif-Regular.woff2" as="font" type="font/woff2" crossorigin>
  <link rel="preload" href="{root}assets/InterVariable.woff2" as="font" type="font/woff2" crossorigin>
  <link rel="stylesheet" href="{root}style.css?v={ASSET_V}">
  <script src="{root}app.js?v={ASSET_V}" defer></script>{extra}
</head>
<body>
  <a class="skip-link" href="#main">Skip to content</a>
  <header class="site-header wrap">
    <a class="brand" href="{root}" aria-label="Homepage"><img class="brand-light" src="{root}assets/wordmark.svg" width="92" height="28" alt=""><img class="brand-dark" src="{root}assets/wordmark-dark.svg" width="92" height="28" alt=""></a>
    <nav class="site-nav" aria-label="Site">
      <a class="nav-optional" href="{root}#say">Say it</a>
      <a class="nav-optional" href="{root}#library">Briefs</a>
      <a class="nav-optional" href="{root}#agents">For agents</a>
      <a href="{REPO}">GitHub</a>
      <button class="theme-toggle" id="theme-toggle" type="button" aria-label="Switch to dark mode" hidden>
        <svg viewBox="0 0 24 24" width="20" height="20" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true">{ICON_MOON}{ICON_SUN}</svg>
      </button>
    </nav>
  </header>
'''


def foot(root):
    return f'''  <footer class="site-footer wrap">
    <nav aria-label="More about ytmd">
      <a href="{DOWNLOAD}">Download</a>
      <a href="{REPO}/blob/main/CHANGELOG.md">Changelog</a>
      <a href="{root}llms.txt">Agent guide</a>
      <a href="{root}blog/michael-dell-ai-native-company/">Blog</a>
      <a href="{REPO}">Source</a>
    </nav>
    <p>Free and open source · MIT</p>
  </footer>
  <p id="copy-status" class="copy-status" role="status" aria-live="polite"></p>
</body>
</html>
'''


def card(v, root, featured=False):
    vid = e(v['id'])
    cls = 'card featured' if featured else 'card'
    kind = v['brief']['verdict']
    label = 'New episode' if featured else e(v['speaker'])
    return f'''          <article class="{cls}">
            <div class="thumb"><img src="{root}assets/videos/{vid}.jpg" width="768" height="432" loading="lazy" decoding="async" alt="{e(v['title'])}, {e(v['speaker'])}"><span class="duration">{clock(v['duration_s'])}</span></div>
            <div class="card-body">
              <p class="card-meta"><span>{label}</span><span class="verdict {kind}">{e(verdict_label(v['brief'], short=True))}</span></p>
              <h4><a href="{root}v/{vid}/">{e(v['task'])}</a></h4>
              <p class="gist">{e(v['brief']['gist'])}</p>{f'<p class="fineprint">{e(v["title"])}</p>' if featured else ''}
            </div>
          </article>'''


def render_index(lib, videos):
    root = './'
    featured = [v for v in videos if v.get('featured')]
    out = [head('ytmd — Skip to the good part',
                'ytmd tells you which YouTube talks are worth your time, plays the parts that matter back to back, and finds every time '
                'anyone said anything. Free, for macOS.',
                BASE, root,
                extra=f'\n  <link rel="stylesheet" href="./say.css?v={ASSET_V}">\n  <script src="./say.js?v={ASSET_V}" defer></script>'
                      '\n  <script type="application/ld+json">' + json.dumps({
                    '@context': 'https://schema.org', '@type': 'SoftwareApplication', 'name': 'ytmd', 'url': BASE,
                    'description': 'Briefs of YouTube talks you can check, and the good parts played back to back.',
                    'applicationCategory': 'Productivity', 'operatingSystem': 'macOS 15+',
                    'softwareVersion': re.search(r'^VERSION = "([^"]+)"', (ROOT / 'ytmd').read_text(), re.M).group(1),
                    'license': REPO + '/blob/main/LICENSE',
                    'offers': {'@type': 'Offer', 'price': '0', 'priceCurrency': 'USD'}}, separators=(',', ':')) + '</script>')]
    out.append(f'''  <main id="main">
    <section class="hero wrap" aria-labelledby="hero-title">
      <h1 id="hero-title">Skip to the <em>good part</em>.</h1>
      <p class="lede">ytmd tells you which YouTube talks are worth watching, then plays the parts that matter back to back: 39 minutes of Karpathy in 3. Every quote is checked word for word against the captions.</p>
      <div class="actions">
        <a class="button" href="{BETA}"><svg viewBox="0 0 16 16" width="16" height="16" fill="currentColor" aria-hidden="true"><path d="M8 1.5a.75.75 0 0 1 .75.75v6.69l2.22-2.22a.75.75 0 1 1 1.06 1.06l-3.5 3.5a.75.75 0 0 1-1.06 0l-3.5-3.5a.75.75 0 0 1 1.06-1.06l2.22 2.22V2.25A.75.75 0 0 1 8 1.5ZM2.75 12.5a.75.75 0 0 0 0 1.5h10.5a.75.75 0 0 0 0-1.5H2.75Z"/></svg>Download the beta for Mac</a>
        <a class="link-button" href="#say">Hear what it can do →</a>
      </div>
      <p class="fineprint">Free · macOS 15+ on Apple silicon · Uses your ChatGPT or Claude subscription · Not notarized yet · <a href="{DOWNLOAD}">Stable 0.5.1</a></p>
      <figure class="shot">
        <img class="shot-light" src="./mac/shots/good-light.webp" width="1600" height="1110" alt="A talk open in ytmd: the video plays its second key moment while the words light up below it, next to the verdict ‘Worth 11 minutes’, a one-line gist, and the moments the good parts are cut from.">
        <img class="shot-dark" src="./mac/shots/good-dark.webp" width="1600" height="1110" alt="The same talk in dark mode: the good parts playing, 3:02 of a 39:31 video.">
        <figcaption>The good parts of a talk, playing. Click any moment, or any word, to jump there.</figcaption>
      </figure>
    </section>

    <section class="section wrap" id="say" aria-labelledby="say-title">
      <div class="section-head">
        <h2 id="say-title">Put words in their mouths</h2>
        <p>ytmd knows when every word was said. Type any sentence and hear it in clips of people really saying it, then send the link to someone.</p>
      </div>
      <div class="sayit" data-clips="{e(SENTENCE)}" data-poster="./assets/videos/YS9In813jJ0.jpg"><noscript><p>“This meeting could have been an email”, cut from three talks. Playing it needs JavaScript.</p></noscript></div>
    </section>

    <dl class="facts wrap">
      <div><dt>The good parts</dt><dd>Each brief picks the moments that carry the talk. Play them as one reel, with the transcript lighting up as they speak.</dd></div>
      <div><dt>Find it</dt><dd>Type a word and see every time it was said across your library. Press play for a supercut, or copy the links.</dd></div>
      <div><dt>Follow channels</dt><dd>New uploads from up to 12 channels, briefed by your own Claude Code or Codex. No ytmd account. Everything stays in ~/ytmd.</dd></div>
    </dl>

    <section class="section wrap" id="library" aria-labelledby="library-title">
      <div class="section-head">
        <h2 id="library-title">30 popular videos, briefed</h2>
        <p>Popular talks on AI, building and companies, briefed by the app. Each one-pager shows the verdict, where to start, the key moments, and one way to use it.</p>
      </div>
      <nav class="filters" aria-label="Brief topics">''')
    out += [f'        <a href="#{e(g["id"])}">{e(g["title"])}</a>' for g in lib['groups']]
    out.append('      </nav>')
    for group in lib['groups']:
        members = [v for v in videos if v['group'] == group['id'] and not v.get('featured')]
        out.append(f'''      <section class="group" id="{e(group["id"])}" aria-labelledby="{e(group["id"])}-title">
        <div class="group-head"><h3 id="{e(group["id"])}-title">{e(group["title"])}</h3><p>{e(group["blurb"])}</p></div>
        <div class="grid">''')
        out += [card(v, root) for v in members]
        out.append('        </div>\n      </section>')
    out.append(f'''      <p class="fineprint library-note">{e(lib["note"])}</p>
    </section>

    <section class="section wrap" id="agents" aria-labelledby="agents-title">
      <div class="cli">
        <div>
          <p class="eyebrow">CLI and agent skill</p>
          <h2 id="agents-title" class="display-2">Use it from your coding agent</h2>
          <p class="muted"><code>ytmd</code> is also a small CLI and skill that give Pi, Codex or Claude Code timestamped evidence from saved videos. Give your agent a video and a task; it reads the parts that matter and cites them.</p>
          <p class="muted">They share the app’s library. Paste this prompt into your agent to set them up.</p>
          <p><a class="link-button" href="{REPO}#install">Prefer the terminal? Install steps →</a></p>
        </div>
        <div class="prompt-box">
          <p id="agent-prompt">{e(AGENT_PROMPT)}</p>
          <div class="bar"><span>Then restart your agent and give it a video link and a task.</span><button class="copy" type="button" data-copy="agent-prompt" hidden>Copy</button></div>
        </div>
      </div>
    </section>
  </main>
''')
    out.append(foot(root))
    return '\n'.join(out)


def render_brief(v, prev, nxt, lib):
    root = '../../'
    vid = v['id']
    brief = v['brief']
    group = next(g for g in lib['groups'] if g['id'] == v['group'])
    caps = 'Automatic captions' if v['captions'] == 'auto' else 'Creator captions'
    url = f'{BASE}v/{vid}/'
    start = brief['startAt'] if brief['verdict'] != 'watch' else 0
    out = [head(f'{v["task"]} — {v["title"]} · ytmd brief', brief['gist'], url, root,
                image=f'{BASE}assets/videos/{vid}.jpg')]
    out.append(f'''  <main id="main" class="narrow">
    <p class="crumbs"><a href="{root}#library">Briefs</a><span aria-hidden="true">/</span><a href="{root}#{e(group["id"])}">{e(group["title"])}</a></p>
    <header class="brief-head">
      <p class="eyebrow">Use it to</p>
      <h1>{e(v["task"])}</h1>
      <p class="source"><a href="{watch_url(vid)}">{e(v["title"])}</a> · {e(v["speaker"])} · {length(v["duration_s"])}</p>
    </header>
    <a class="player" href="{watch_url(vid, start or None)}" aria-label="Watch on YouTube{f' from {clock(start)}' if start else ''}">
      <img src="{root}assets/videos/{e(vid)}.jpg" width="768" height="432" alt="">
      <span class="play button"><svg viewBox="0 0 16 16" width="16" height="16" aria-hidden="true"><path d="M4.5 2.8v10.4a.6.6 0 0 0 .9.5l8.3-5.2a.6.6 0 0 0 0-1L5.4 2.3a.6.6 0 0 0-.9.5Z"/></svg>{'Watch from ' + clock(start) if start else 'Watch on YouTube'}</span>
    </a>
    <p class="verdict-row"><span class="verdict {brief["verdict"]}">{e(verdict_label(brief))}</span></p>
    <p class="gist-line">{e(brief["gist"])}</p>
    <p class="summary">{e(brief["summary"])}</p>
    <p class="audience">{e(brief["audience"])}</p>
    <div class="start"><strong>Start at <a class="time" href="{watch_url(vid, brief["startAt"])}">{clock(brief["startAt"])}</a></strong><p>{e(brief["startReason"])}</p></div>

    <section class="brief-section" aria-labelledby="use-title">
      <h2 id="use-title">Put it to work</h2>
      <div class="use">
        <h3>{e(v["task"])}</h3>
        <ol>''')
    out += [f'          <li>{e(step)}</li>' for step in v['steps']]
    out.append(f'''        </ol>
        <p class="label">Our adaptation of the ideas, not the speaker’s instructions.</p>
      </div>
    </section>

    <section class="brief-section" aria-labelledby="moments-title">
      <h2 id="moments-title">Key moments</h2>
      <ol class="moments" role="list">''')
    for p in v['points']:
        out.append(f'''        <li>
          <a class="time" href="{watch_url(vid, p["seconds"])}" aria-label="Watch from {clock(p["seconds"])}">{clock(p["seconds"])}</a>
          <div><h3>{e(p["title"])}</h3><p class="detail">{e(p["detail"])}</p><blockquote><p>“{e(p["quote"])}”</p></blockquote></div>
        </li>''')
    out.append('''      </ol>
    </section>

    <section class="brief-section" aria-labelledby="chapters-title">
      <h2 id="chapters-title">Chapters</h2>
      <ol class="chapters" role="list">''')
    out += [f'        <li><a class="time" href="{watch_url(vid, c["start"])}">{clock(c["start"])}</a><span>{e(c["title"])}</span></li>'
            for c in v['chapters']]
    written = brief['createdAt'][:10]
    out.append(f'''      </ol>
    </section>

    <section class="brief-section" aria-labelledby="limits-title">
      <h2 id="limits-title">Read with care</h2>
      <ul class="limits">''')
    out += [f'        <li>{e(c)}</li>' for c in brief['caveats']]
    out.append(f'''        <li>{caps}; they may contain errors. Quotes were checked word for word against them. The summary and verdict are the model’s reading and are not verified.</li>
      </ul>
      <p class="brief-foot">Brief written by ytmd for Mac (Deep notes, through {e(brief["agent"])}) on {written}, from the full captions.</p>
    </section>

    <nav class="next" aria-label="More briefs">
      <a href="../{e(prev["id"])}/" aria-label="Previous brief: {e(prev["task"])}"><span>Previous</span><strong>{e(prev["task"])}</strong></a>
      <a href="../{e(nxt["id"])}/" aria-label="Next brief: {e(nxt["task"])}"><span>Next</span><strong>{e(nxt["task"])}</strong></a>
    </nav>
  </main>
''')
    out.append(foot(root))
    return '\n'.join(out)


def render_say():
    page = head('Said with ytmd', 'A sentence cut together from clips of real talks.', BASE + 'say/', '../',
                extra=f'\n  <meta name="robots" content="noindex">\n  <link rel="stylesheet" href="../say.css?v={ASSET_V}">'
                      f'\n  <script src="../say.js?v={ASSET_V}" defer></script>')
    return page + '''  <main id="main" class="wrap">
    <h1 class="vh">A sentence said with ytmd</h1>
    <div class="sayit"></div>
    <p class="actions"><a class="button" href="../">Make your own with ytmd</a></p>
  </main>
''' + foot('../')


def order(lib, videos):
    """Featured first, then group order, matching the home page."""
    featured = [v for v in videos if v.get('featured')]
    rest = [v for g in lib['groups'] for v in videos if v['group'] == g['id'] and not v.get('featured')]
    return featured + rest


def render_all():
    lib, videos = load()
    pages = {SITE / 'index.html': render_index(lib, videos), SITE / 'say' / 'index.html': render_say()}
    ordered = order(lib, videos)
    for i, v in enumerate(ordered):
        pages[SITE / 'v' / v['id'] / 'index.html'] = render_brief(v, ordered[i - 1], ordered[(i + 1) % len(ordered)], lib)
    urls = [BASE] + [f'{BASE}v/{v["id"]}/' for v in ordered] + [BASE + 'blog/michael-dell-ai-native-company/']
    pages[SITE / 'sitemap.xml'] = ('<?xml version="1.0" encoding="UTF-8"?>\n<urlset xmlns="http://www.sitemaps.org/schemas/sitemap/0.9">\n'
                                   + ''.join(f'  <url><loc>{u}</loc></url>\n' for u in urls) + '</urlset>\n')
    return pages


if __name__ == '__main__':
    pages = render_all()
    if '--check' in sys.argv:
        stale = [str(p.relative_to(ROOT)) for p, html in pages.items() if not p.exists() or p.read_text() != html]
        if stale:
            raise SystemExit('Stale site pages; run python3 tools/render_site.py: ' + ', '.join(stale))
        print(f'{len(pages)} site pages match the library')
    else:
        for path, html in pages.items():
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_text(html)
        print(f'Wrote {len(pages)} pages')
