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
from html import escape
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


def local_links_resolve(case, page_path, doc):
    for tag, attrs in doc.elements:
        for field in ("href", "src"):
            value = attrs.get(field, "")
            if not value:
                continue
            parsed = urlparse(value)
            if parsed.scheme or parsed.netloc:
                continue
            target = page_path.parent / unquote(parsed.path) if parsed.path else page_path
            case.assertFalse(parsed.path.startswith("/"), "Use relative paths for GitHub project Pages: " + value)
            case.assertTrue(target.exists(), f"{page_path.relative_to(SITE)} → {value}")
            if parsed.fragment:
                target_doc = Document()
                target_doc.feed((target / "index.html" if target.is_dir() else target).read_text())
                case.assertIn(parsed.fragment, target_doc.ids, value)


def parse(path):
    doc = Document()
    doc.feed(path.read_text())
    return doc


class LandingPage(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.doc = parse(SITE / "index.html")
        cls.readme = (ROOT / "README.md").read_text()
        cls.cli_docs = (ROOT / "docs/cli.md").read_text()
        cls.library = json.loads((ROOT / "examples/library.json").read_text())
        cls.videos = cls.library["videos"]
        cls.briefs = json.loads((ROOT / "examples/library-briefs.json").read_text())["videos"]

    def test_local_assets_and_anchors_exist(self):
        local_links_resolve(self, SITE / "index.html", self.doc)
        for path in re.findall(r"url\(['\"]?([^)'\"]+)", (SITE / "style.css").read_text()):
            self.assertTrue((SITE / path).exists(), path)

    def test_one_site_leads_with_the_mac_app(self):
        main = self.doc.text["main"]
        self.assertEqual(sum(tag == "h1" for tag, _ in self.doc.elements), 1)
        self.assertIn("good part", self.doc.text["hero-title"])
        self.assertIn("https://github.com/gvkhosla/ytmd/releases/tag/v1.0.0-beta.2", [a.get("href") for tag, a in self.doc.elements if tag == "a"])
        hrefs = [a.get("href") for tag, a in self.doc.elements if tag == "a"]
        self.assertIn("https://github.com/gvkhosla/ytmd/releases/latest", hrefs)
        self.assertIn("Not notarized", main)
        self.assertIn("checked word for word", main)
        shots = [a for tag, a in self.doc.elements if tag == "img" and "mac/shots/" in a.get("src", "")]
        self.assertGreaterEqual(len(shots), 2, "Show the app in light and dark")
        for attrs in shots:
            self.assertTrue(attrs.get("alt"))
            self.assertTrue(attrs.get("width") and attrs.get("height"))
        solid = [a for tag, a in self.doc.elements if "button" in a.get("class", "").split()]
        self.assertEqual(len(solid), 1, "One primary action per page")

    def test_the_sentence_demo_uses_only_library_videos(self):
        demo = next(a for _, a in self.doc.elements if a.get("class") == "sayit")
        ids = {part.split(".")[0] for part in demo["data-clips"].split("~")}
        self.assertLessEqual(ids, {v["id"] for v in self.videos})
        self.assertTrue((SITE / demo["data-poster"]).exists())
        self.assertNotIn("youtube.com/iframe_api\"", (SITE / "index.html").read_text(), "The player loads only when asked")
        self.assertIn("noindex", (SITE / "say/index.html").read_text())

    def test_every_stylesheet_uses_the_shared_tokens(self):
        tokens = (ROOT / "blood/web/tokens.css").read_text()
        self.assertIn(tokens, (SITE / "style.css").read_text(), "Run blood/tools/embed.sh")
        for path in ("site/style.css", "site/blog/article.css", "site/say.css", "blood/web/app.css"):
            own = (ROOT / path).read_text().split("/* tokens end */")[-1]
            self.assertGreater(len(own), 200, f"{path} is empty")
            strays = re.findall(r"font-size: [\d.]+(?:rem|px)|font: [^;]* [\d.]+(?:rem|px)/|font-weight: (?!400|500|600|100 900)\d+|border-radius: [1-9][\d.]*(?:rem|px)|#[0-9a-fA-F]{6}\b", own)
            self.assertEqual(strays, [], path)

    def test_old_mac_page_redirects_home(self):
        text = (SITE / "mac/index.html").read_text()
        self.assertIn('http-equiv="refresh"', text)
        self.assertIn('url=../', text)
        self.assertIn('noindex', text)
        self.assertTrue((SITE / "mac/shots/brief-light.webp").exists())

    def test_library_is_thirty_popular_videos(self):
        ids = [v["id"] for v in self.videos]
        self.assertEqual(len(ids), len(set(ids)))
        self.assertEqual(len(ids), 30)
        self.assertFalse(any(v.get("featured") for v in self.videos))
        groups = {g["id"] for g in self.library["groups"]}
        for video in self.videos:
            self.assertRegex(video["id"], r"^[A-Za-z0-9_-]{11}$")
            self.assertIn(video["group"], groups)
            self.assertEqual(len(video["steps"]), 3)
            self.assertLessEqual(len(video["task"].split()), 10)
            self.assertIn(video["id"], self.briefs)
            brief = self.briefs[video["id"]]
            self.assertGreaterEqual(len(brief["chapters"]), 5, "Every library video has chapters")
            self.assertGreaterEqual(len(brief["points"]), 8)
            self.assertIn(brief["brief"]["verdict"], ("watch", "skim", "skip"))
            image = SITE / "assets/videos" / (video["id"] + ".jpg")
            self.assertEqual(image.read_bytes()[:2], b"\xff\xd8")
            self.assertLess(image.stat().st_size, 150000)
            self.assertIn(f"https://i.ytimg.com/vi/{video['id']}/", image.read_bytes()[:400].decode("latin-1"))

    def test_every_card_links_to_its_one_pager(self):
        links = [a["href"] for tag, a in self.doc.elements if tag == "a" and a.get("href", "").startswith("./v/")]
        self.assertEqual(sorted(links), sorted(f"./v/{v['id']}/" for v in self.videos))
        sitemap = (SITE / "sitemap.xml").read_text()
        for video in self.videos:
            self.assertIn(f"https://gvkhosla.github.io/ytmd/v/{video['id']}/", sitemap)

    def test_one_pagers_quote_the_captions_and_say_what_is_ours(self):
        for video in self.videos:
            path = SITE / "v" / video["id"] / "index.html"
            doc = parse(path)
            local_links_resolve(self, path, doc)
            self.assertEqual(sum(tag == "h1" for tag, _ in doc.elements), 1)
            text = path.read_text()
            brief = self.briefs[video["id"]]
            for point in brief["points"]:
                self.assertIn(escape(point["quote"]), text)
                self.assertIn(f"https://www.youtube.com/watch?v={video['id']}&amp;t={int(point['seconds'])}s", text)
                self.assertLess(point["seconds"], brief["duration_s"])
            for step in video["steps"]:
                self.assertIn(escape(step), text)
            self.assertIn("Our adaptation of the ideas, not the speaker’s instructions.", doc.text["main"])
            self.assertIn("may contain errors", doc.text["main"])
            self.assertIn("are not verified", doc.text["main"])

    def test_site_matches_the_renderer(self):
        renderer = runpy.run_path(str(ROOT / "tools/render_site.py"), run_name="site_check")
        for page, html in renderer["render_all"]().items():
            self.assertEqual(page.read_text(), html, f"{page.relative_to(ROOT)} is stale; run tools/render_site.py")

    def test_blog_article_is_discoverable_and_shareable(self):
        article_path = SITE / "blog/michael-dell-ai-native-company/index.html"
        article = parse(article_path)
        url = "https://gvkhosla.github.io/ytmd/blog/michael-dell-ai-native-company/"
        meta = {a.get("property", a.get("name")): a.get("content") for tag, a in article.elements if tag == "meta"}
        self.assertEqual(meta["og:url"], url)
        self.assertEqual(meta["og:type"], "article")
        self.assertIn(url, (SITE / "sitemap.xml").read_text())
        self.assertEqual(sum(tag == "h1" for tag, _ in article.elements), 1)
        videos = [a for tag, a in article.elements if tag == "iframe"]
        self.assertEqual(videos[0]["src"], "https://www.youtube-nocookie.com/embed/eRiXHKfFoM8?start=707")
        citations = [a["href"] for tag, a in article.elements if a.get("class") == "citation"]
        self.assertEqual(citations, [f"https://www.youtube.com/watch?v=eRiXHKfFoM8&t={t}s" for t in (597, 772, 829, 972, 1058)])
        local_links_resolve(self, article_path, article)

    def test_copy_targets_and_accessible_controls(self):
        copies = []
        for tag, attrs in self.doc.elements:
            if "data-copy" in attrs:
                self.assertEqual(tag, "button")
                self.assertEqual(attrs.get("type"), "button")
                self.assertIn("hidden", attrs, "No inert copy button without JavaScript")
                self.assertTrue(self.doc.text[attrs["data-copy"]].strip())
                copies.append(attrs["data-copy"])
        self.assertEqual(copies, ["agent-prompt"])
        self.assertEqual(self.doc.ids["copy-status"][1]["role"], "status")
        self.assertEqual(self.doc.ids["copy-status"][1]["aria-live"], "polite")

    def test_setup_prompt_matches_docs(self):
        prompt = " ".join(self.doc.text["agent-prompt"].split())
        self.assertIn(prompt, " ".join(self.cli_docs.split()))
        self.assertTrue(any(a.get("href") == "https://github.com/gvkhosla/ytmd#install" for _, a in self.doc.elements))

    def test_install_commands_match_readme_and_release(self):
        blocks = re.findall(r'```bash\n(.*?)\n```', self.cli_docs, re.S)
        commands = next(b for b in blocks if b.startswith('brew install'))
        linux = next(b for b in blocks if b.startswith('pipx install'))
        readme_blocks = re.findall(r'```bash\n(.*?)\n```', self.readme, re.S)
        self.assertIn(commands, readme_blocks, 'README install path matches docs/cli.md')
        self.assertIn('## Use it from your coding agent', self.readme)
        self.assertIn('### Install', self.readme)
        self.assertEqual(linux, commands.replace('brew install python yt-dlp', 'pipx install yt-dlp'))
        version = re.search(r'^VERSION = "([^"]+)"', (ROOT / "ytmd").read_text(), re.M).group(1)
        self.assertIn(f"/v{version}/install.sh", commands)
        self.assertIn("--agent all", commands)
        self.assertNotIn("sudo", commands)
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

    def test_no_external_scripts_styles_or_images(self):
        pages = [SITE / "index.html"] + [SITE / "v" / v["id"] / "index.html" for v in self.videos]
        for path in pages:
            for tag, attrs in parse(path).elements:
                if tag in ("script", "img", "iframe") or (tag == "link" and attrs.get("rel") in ("stylesheet", "preload")):
                    resource = attrs.get("src", attrs.get("href", ""))
                    self.assertFalse(urlparse(resource).netloc, f"{path.relative_to(SITE)}: {resource}")

    def test_share_metadata_and_image(self):
        meta = {attrs.get("property", attrs.get("name")): attrs.get("content") for tag, attrs in self.doc.elements if tag == "meta"}
        self.assertEqual(meta["og:url"], "https://gvkhosla.github.io/ytmd/")
        self.assertEqual(meta["twitter:card"], "summary_large_image")
        self.assertEqual(meta["og:image"], meta["twitter:image"])
        data = (SITE / "assets/social.png").read_bytes()
        self.assertEqual(data[:8], b"\x89PNG\r\n\x1a\n")
        self.assertEqual(struct.unpack(">II", data[16:24]), (1200, 630))
        structured = re.search(r'<script type="application/ld\+json">(.*?)</script>', (SITE / "index.html").read_text()).group(1)
        self.assertEqual(json.loads(structured)["name"], "ytmd")

    def test_semantic_structure(self):
        self.assertEqual(sum(tag == "main" for tag, _ in self.doc.elements), 1)
        for tag, attrs in self.doc.elements:
            if tag == "img":
                self.assertIn("alt", attrs)
            if tag == "nav":
                self.assertIn("aria-label", attrs)
        script = (SITE / "app.js").read_text()
        self.assertNotIn("fetch(", script)
        self.assertNotIn(".innerHTML", script)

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

    def test_fonts_are_self_hosted_and_licensed(self):
        self.assertTrue((SITE / 'assets/InstrumentSerif-Regular.woff2').exists())
        self.assertIn('SIL Open Font License', (SITE / 'assets/InstrumentSerif-OFL.txt').read_text())
        self.assertTrue((SITE / 'assets/wordmark-dark.svg').exists())


if __name__ == "__main__":
    unittest.main()
