"""Static website checks; no Node dependencies or network access required."""
from collections import defaultdict
from html.parser import HTMLParser
from pathlib import Path
import re
import json
import runpy
import shlex
import struct
import unittest
from urllib.parse import unquote, urlparse

ROOT = Path(__file__).resolve().parents[1]
SITE = ROOT / "site"


class Document(HTMLParser):
    VOID = {"area", "base", "br", "col", "embed", "hr", "img", "input", "link", "meta", "param", "source", "track", "wbr"}

    def __init__(self):
        super().__init__()
        self.elements = []
        self.ids = {}
        self.text = defaultdict(str)
        self.stack = []

    def handle_starttag(self, tag, pairs):
        attrs = dict(pairs)
        self.elements.append((tag, attrs))
        key = attrs.get("id")
        if key:
            if key in self.ids:
                raise ValueError("Duplicate ID: " + key)
            self.ids[key] = (tag, attrs)
        if tag not in self.VOID:
            self.stack.append((tag, key))

    def handle_endtag(self, tag):
        for i in range(len(self.stack) - 1, -1, -1):
            if self.stack[i][0] == tag:
                self.stack = self.stack[:i]
                break

    def handle_data(self, data):
        for _, key in self.stack:
            if key:
                self.text[key] += data


class LandingPage(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.doc = Document()
        cls.doc.feed((SITE / "index.html").read_text())
        cls.readme = (ROOT / "README.md").read_text()
        # The full CLI reference moved out of the README; the README keeps one install path.
        cls.cli_docs = (ROOT / "docs/cli.md").read_text()
        cls.videos = json.loads((ROOT / 'examples/videos.json').read_text())['videos']

    def test_local_assets_and_anchors_exist(self):
        for tag, attrs in self.doc.elements:
            for field in ("src", "href"):
                value = attrs.get(field, "")
                if not value:
                    continue
                parsed = urlparse(value)
                if parsed.scheme or parsed.netloc:
                    continue
                if parsed.path:
                    self.assertFalse(parsed.path.startswith("/"), "Use relative paths for GitHub project Pages")
                    self.assertTrue((SITE / unquote(parsed.path)).exists(), value)
                if parsed.fragment:
                    self.assertIn(parsed.fragment, self.doc.ids)
        for path in re.findall(r"url\(['\"]?([^)'\"]+)", (SITE / "style.css").read_text()):
            self.assertTrue((SITE / path).exists(), path)

    def test_mac_preview_is_discoverable_and_works_without_javascript(self):
        path = SITE / "mac/index.html"
        page = Document()
        page.feed(path.read_text())
        self.assertEqual(sum(tag == "h1" for tag, _ in page.elements), 1)
        self.assertTrue(any(a.get("href") == "./mac/" for _, a in self.doc.elements))
        self.assertIn("https://gvkhosla.github.io/ytmd/mac/", (SITE / "sitemap.xml").read_text())
        hrefs = {a["href"] for tag, a in page.elements if tag == "a"}
        # The Mac download is the repository's latest release (asset ytmd-mac-arm64.zip).
        self.assertIn("https://github.com/gvkhosla/ytmd/releases/latest", hrefs)
        self.assertIn("not notarized", page.text["main"].lower())
        self.assertIn("No Google sign-in", page.text["main"])
        # Briefs are the headline; their limits must stay visible.
        self.assertIn("Quotes are checked; interpretations aren’t", page.text["main"])
        for tag, attrs in page.elements:
            if tag == "img" and "shots/" in attrs.get("src", ""):
                self.assertTrue(attrs.get("alt"), attrs.get("src"))
                self.assertTrue(attrs.get("width") and attrs.get("height"), attrs.get("src"))
        for tag, attrs in page.elements:
            for field in ("href", "src"):
                value = attrs.get(field, "")
                if not value:
                    continue
                parsed = urlparse(value)
                if parsed.scheme or parsed.netloc:
                    continue
                if parsed.path:
                    self.assertFalse(parsed.path.startswith("/"), value)
                    self.assertTrue((path.parent / unquote(parsed.path)).exists(), value)
                if parsed.fragment:
                    self.assertIn(parsed.fragment, page.ids)

    def test_michael_dell_article_is_discoverable_and_shareable(self):
        article_path = SITE / 'blog/michael-dell-ai-native-company/index.html'
        article = Document()
        article.feed(article_path.read_text())
        url = 'https://gvkhosla.github.io/ytmd/blog/michael-dell-ai-native-company/'
        meta = {a.get('property', a.get('name')): a.get('content') for tag, a in article.elements if tag == 'meta'}
        self.assertEqual(meta['og:url'], url)
        self.assertEqual(meta['og:type'], 'article')
        self.assertIn('twitter:card', meta)
        self.assertTrue(any(a.get('href') == './blog/michael-dell-ai-native-company/' for _, a in self.doc.elements))
        self.assertIn(url, (SITE / 'sitemap.xml').read_text())
        self.assertEqual(sum(tag == 'h1' for tag, _ in article.elements), 1)
        videos = [a for tag, a in article.elements if tag == 'iframe']
        self.assertEqual(len(videos), 1)
        self.assertEqual(videos[0]['src'], 'https://www.youtube-nocookie.com/embed/eRiXHKfFoM8?start=707')
        self.assertTrue(videos[0]['title'])
        self.assertIn('allowfullscreen', videos[0])
        citations = [a['href'] for tag, a in article.elements if a.get('class') == 'citation']
        self.assertEqual(citations, [f'https://www.youtube.com/watch?v=eRiXHKfFoM8&t={t}s' for t in (597, 772, 829, 972, 1058)])
        for tag, attrs in article.elements:
            for field in ('href', 'src'):
                value = attrs.get(field, '')
                if not value:
                    continue
                parsed = urlparse(value)
                if parsed.scheme or parsed.netloc:
                    continue
                target = article_path.parent / unquote(parsed.path) if parsed.path else article_path
                self.assertTrue(target.exists(), value)
                if parsed.fragment:
                    target_doc = Document()
                    target_doc.feed((target / 'index.html' if target.is_dir() else target).read_text())
                    self.assertIn(parsed.fragment, target_doc.ids)

    def test_copy_targets_and_accessible_controls(self):
        copies = []
        for tag, attrs in self.doc.elements:
            if "data-copy" in attrs:
                self.assertEqual(tag, "button")
                self.assertEqual(attrs.get("type"), "button")
                self.assertIn(attrs["data-copy"], self.doc.ids)
                self.assertTrue(self.doc.text[attrs["data-copy"]].strip())
                copies.append(attrs["data-copy"])
        self.assertEqual(copies, ["agent-prompt"], 'Keep one primary copy action')
        self.assertEqual(self.doc.ids["copy-status"][1]["role"], "status")
        self.assertEqual(self.doc.ids["copy-status"][1]["aria-live"], "polite")

    def test_install_commands_match_readme_and_release(self):
        blocks = re.findall(r'```bash\n(.*?)\n```', self.cli_docs, re.S)
        commands = next(b for b in blocks if b.startswith('brew install'))
        linux = next(b for b in blocks if b.startswith('pipx install'))
        readme_blocks = re.findall(r'```bash\n(.*?)\n```', self.readme, re.S)
        self.assertIn(commands, readme_blocks, 'README install path matches docs/cli.md')
        self.assertIn('## Use it from your coding agent', self.readme)
        self.assertIn('### Install', self.readme)
        self.assertEqual(linux, commands.replace('brew install python yt-dlp', 'pipx install yt-dlp'))
        self.assertTrue(any(a.get('href') == 'https://github.com/gvkhosla/ytmd#install' for _, a in self.doc.elements), 'Terminal setup remains one link away')
        version = re.search(r'^VERSION = "([^"]+)"', (ROOT / "ytmd").read_text(), re.M).group(1)
        self.assertIn(f"/v{version}/install.sh", commands)
        self.assertIn("--agent all", commands)
        self.assertNotIn("sudo", commands)
        # Fresh pipx installs may not yet be on PATH when the installer checks yt-dlp.
        self.assertLess(commands.index('export PATH='), commands.index('sh /tmp/install-ytmd.sh'))

    def test_agent_guide_is_static_and_versioned(self):
        text = (SITE / "llms.txt").read_text()
        version = re.search(r'^VERSION = "([^"]+)"', (ROOT / "ytmd").read_text(), re.M).group(1)
        self.assertIn(f"/v{version}/install.sh", text)
        self.assertIn("--context", text)
        self.assertIn("language_mismatch", text)
        self.assertIn("untrusted", text)
        links = [attrs for tag, attrs in self.doc.elements if tag == "link"]
        self.assertTrue(any(a.get("rel") == "alternate" and a.get("type") == "text/plain" and a.get("href") == "./llms.txt" for a in links))

    def test_documented_workflow_commands_still_parse(self):
        cli = runpy.run_path(str(ROOT / 'ytmd'), run_name='site_check')
        blocks = re.findall(r'```bash\n(.*?)\n```', self.cli_docs, re.S)
        workflow = next(b for b in blocks if b.startswith('ytmd add'))
        for command in workflow.splitlines():
            args = shlex.split(command)
            self.assertEqual(args[0], 'ytmd')
            self.assertIn(cli['parser']().parse_args(args[1:]).command, ('add', 'info', 'context', 'read'))

    def test_no_external_scripts_or_stylesheets(self):
        for tag, attrs in self.doc.elements:
            if tag in ("script", "img", "iframe") or (tag == "link" and attrs.get("rel") in ("stylesheet", "preload")):
                resource = attrs.get("src", attrs.get("href", ""))
                self.assertFalse(urlparse(resource).netloc, resource)

    def test_share_metadata_and_image(self):
        meta = {attrs.get("property", attrs.get("name")): attrs.get("content") for tag, attrs in self.doc.elements if tag == "meta"}
        self.assertEqual(meta["og:url"], "https://gvkhosla.github.io/ytmd/")
        self.assertEqual(meta["twitter:card"], "summary_large_image")
        self.assertEqual(meta["og:image"], meta["twitter:image"])
        image = SITE / "assets/social.png"
        data = image.read_bytes()
        self.assertEqual(data[:8], b"\x89PNG\r\n\x1a\n")
        self.assertEqual(struct.unpack(">II", data[16:24]), (1200, 630))

    def test_semantic_structure(self):
        self.assertEqual(sum(tag == "h1" for tag, _ in self.doc.elements), 1)
        self.assertEqual(sum(tag == "main" for tag, _ in self.doc.elements), 1)
        for tag, attrs in self.doc.elements:
            if tag == "img":
                self.assertIn("alt", attrs)
            if tag == "nav":
                self.assertIn("aria-label", attrs)
        self.assertIn("<noscript>", (SITE / "index.html").read_text())

    def test_v05_task_prompt_and_discovery_links(self):
        text = (SITE / "index.html").read_text()
        self.assertIn('Give your agent a video and a task.', self.doc.text['main'])
        self.assertIn('not a summary', self.doc.text['main'])
        structured = re.search(r'<script type="application/ld\+json">(.*?)</script>', text).group(1)
        schema = json.loads(structured)
        self.assertEqual(schema["name"], "ytmd")
        self.assertEqual(schema["softwareVersion"], re.search(r'^VERSION = "([^"]+)"', (ROOT / "ytmd").read_text(), re.M).group(1))
        self.assertIn("examples/README.md", text)
        self.assertTrue((ROOT / "examples/README.md").exists())
        self.assertTrue((ROOT / "evals/README.md").exists())
        self.assertIn("https://gvkhosla.github.io/ytmd/", (SITE / "sitemap.xml").read_text())

    def test_real_videos_have_balanced_categories_and_quotes(self):
        self.assertEqual(len(self.videos), 7)
        self.assertEqual(len({v['id'] for v in self.videos}), 7)
        self.assertEqual([v['id'] for v in self.videos if v['category'] == 'featured'], ['p8Ojkk2AL6s'])
        self.assertEqual(self.videos[0]['category'], 'featured')
        self.assertEqual(sum(v['category'] == 'technical' for v in self.videos), 3)
        self.assertEqual(sum(v['category'] == 'business' for v in self.videos), 3)
        self.assertIn('MZ14rrkHVbg', {v['id'] for v in self.videos})
        self.assertIn('Dwarkesh Patel', {v['channel'] for v in self.videos})
        for video in self.videos:
            self.assertRegex(video['id'], r'^[A-Za-z0-9_-]{11}$')
            evidence = self.doc.text['evidence-' + video['id']]
            for excerpt in video['evidence']:
                self.assertIn(excerpt['quote'], evidence)
                self.assertGreaterEqual(excerpt['start'], 0)
                self.assertLess(excerpt['start'], video['duration_s'])
            self.assertLessEqual(sum(len(e['quote'].split()) for e in video['evidence']), 60)
            self.assertIn(video['coverage'], evidence)
            self.assertIn('captions; may contain errors.', evidence)
            self.assertEqual(len(video['plan']), 3)
            self.assertLessEqual(len(video['result'].split()), 25)
            image = SITE / 'assets/videos' / (video['id'] + '.jpg')
            self.assertEqual(image.read_bytes()[:2], b'\xff\xd8')
            self.assertLess(image.stat().st_size, 150000)
        self.assertNotIn('synthetic', self.doc.text['use'])
        self.assertIn('Plans are our adaptations', self.doc.text['use'])
        self.assertIn('not speaker instructions or full-video reviews', self.doc.text['use'])
        self.assertIn('Latest episode', self.doc.text['use'])
        self.assertIn('Builders', self.doc.text['use'])
        self.assertIn('Business', self.doc.text['use'])

    def test_real_timestamps_and_native_disclosures(self):
        citations = [a['href'] for tag, a in self.doc.elements if a.get('class') == 'citation']
        expected = [f"https://www.youtube.com/watch?v={v['id']}&t={int(e['start'])}s"
                    for v in self.videos for e in v['evidence']]
        self.assertEqual(citations, expected)
        for video in self.videos:
            tag, attrs = self.doc.ids['plan-' + video['id']]
            self.assertEqual(tag, 'details')
            self.assertNotIn('open', attrs)
            self.assertNotIn('hidden', attrs)
        self.assertNotIn('role="tab"', (SITE / 'index.html').read_text())

    def test_static_examples_match_the_renderer(self):
        renderer = runpy.run_path(str(ROOT / 'tools/render_examples.py'), run_name='site_check')
        self.assertIn(renderer['render'](), (SITE / 'index.html').read_text())

    def test_demo_precedes_installation_and_keeps_terminal_optional(self):
        text = (SITE / 'index.html').read_text()
        self.assertLess(text.index('id="use"'), text.index('id="install"'))
        self.assertEqual(self.doc.ids['install'][0], 'details')
        self.assertNotIn('<input', text, 'Do not imply this static site accepts videos')
        self.assertLess(len(self.doc.text['main'].split()), 1300, 'Seven expanded plans must still stay concise')
        script = (SITE / 'app.js').read_text()
        self.assertNotIn('fetch(', script)
        self.assertNotIn('.innerHTML', script)

    def test_technical_explanation_is_short_and_specific(self):
        text = (SITE / 'index.html').read_text()
        section = re.search(r'<section class="how-it-works"[^>]*>(.*?)</section>', text, re.S).group(1)
        words = re.sub(r'<[^>]+>', ' ', section).split()
        self.assertLessEqual(len(words), 80)
        for term in ('SQLite', 'Markdown', 'Full-text search', 'Timestamped', 'FTS5', 'offline'):
            self.assertIn(term, section)
        self.assertIn('Your model may not be.', section)
        self.assertLess(text.index('id="use"'), text.index('class="how-it-works"'))
        self.assertLess(text.index('class="how-it-works"'), text.index('class="setup"'))

    def test_theme_bootstraps_before_styles_and_has_accessible_toggle(self):
        text = (SITE / 'index.html').read_text()
        self.assertLess(text.index('src="./theme.js'), text.index('rel="stylesheet"'))
        tag, attrs = self.doc.ids['theme-toggle']
        self.assertEqual(tag, 'button')
        self.assertEqual(attrs['type'], 'button')
        self.assertEqual(attrs['aria-label'], 'Switch to dark mode')
        self.assertIn('hidden', attrs, 'No inert toggle when JavaScript is disabled')
        self.assertIn('prefers-color-scheme: dark', (SITE / 'style.css').read_text())
        script = (SITE / 'theme.js').read_text()
        self.assertIn("localStorage.setItem('ytmd-theme'", script)
        self.assertNotIn('fetch(', script)
        self.assertNotIn('.innerHTML', script)

    def test_display_font_is_self_hosted_and_licensed(self):
        self.assertTrue((SITE / 'assets/BarlowSemiCondensed-SemiBold.ttf').exists())
        self.assertIn('SIL OPEN FONT LICENSE', (SITE / 'assets/Barlow-OFL.txt').read_text())
        self.assertTrue((SITE / 'assets/wordmark-dark.svg').exists())

    def test_first_use_prompt_is_concrete_and_progressively_disclosed(self):
        tag, attrs = self.doc.ids["first-use"]
        self.assertEqual(tag, "details")
        self.assertNotIn("open", attrs)
        self.assertNotIn("hidden", attrs)
        self.assertTrue(any(a.get("href") == "#first-use" for _, a in self.doc.elements))
        prompt = self.doc.text["first-prompt"]
        first_video = next(v for v in self.videos if v['category'] == 'technical')
        self.assertIn("https://www.youtube.com/watch?v=" + first_video["id"], prompt)
        for phrase in ("simplify my agent architecture", "Use ytmd", "one change to test",
                       "Cite timestamps", "separate speaker claims", "what you actually read"):
            self.assertIn(phrase, prompt)
        self.assertIn("restart your agent", self.doc.text["first-use"])
        self.assertIn("what was read", self.doc.text["first-use"])

    def test_setup_prompt_matches_readme(self):
        prompt = " ".join(self.doc.text["agent-prompt"].split())
        self.assertIn(prompt, " ".join(self.cli_docs.split()))


if __name__ == "__main__":
    unittest.main()
