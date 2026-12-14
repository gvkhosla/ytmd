#!/usr/bin/env python3
"""Run the Python CLI and the Rust CLI side by side and compare what they print.

Each CLI gets its own library built from the same local caption files (no
network, no yt-dlp). Every step's stdout, stderr and exit code must match after
masking the two things that legitimately differ: the library path and save
timestamps.

    cargo build --manifest-path cli/Cargo.toml
    python3 tests/conformance.py [--rust cli/target/debug/ytmd] [-k FILTER] [-v]
"""
from __future__ import annotations

import argparse
import difflib
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
A, B, C = "jNQXAC9IVRw", "dQw4w9WgXcQ", "aircAruvnKk"

VTT = """WEBVTT

00:00:00.000 --> 00:00:04.000
Use List<T> to store data &amp; more.

00:00:04.500 --> 00:00:09.000
Cache invalidation requires care.

00:01:00.000 --> 00:01:05.000
Cache invalidation is hard. Naming things too.

00:01:05.500 --> 00:01:09.250
The second hard thing is <b>naming</b>.

00:02:00.000 --> 00:02:03.000
Off by one errors are the third.

00:10:00.000 --> 00:10:04.000
A late remark about caching.
"""

SRT = """1
00:00:01,000 --> 00:00:03,500
Transformers attend to every token.

2
00:00:03,600 --> 00:00:07,000
Attention is a weighted sum of values.

3
00:00:40,000 --> 00:00:44,000
Cache the keys and values for speed.

4
00:01:30,000 --> 00:01:34,000
Caching makes decoding fast.
"""

JSON3 = json.dumps({"events": [
    {"tStartMs": 0, "dDurationMs": 2500, "segs": [{"utf8": "A neuron holds a number"}]},
    {"tStartMs": 2500, "dDurationMs": 2000, "segs": [{"utf8": " between zero and one."}]},
    {"tStartMs": 31000, "dDurationMs": 4000, "segs": [{"utf8": "Weights and biases é ü 😀"}]},
    {"tStartMs": 65000, "dDurationMs": 3000, "segs": [{"utf8": "Gradient descent finds them."}]},
]}, ensure_ascii=False)

# A stand-in for yt-dlp: answers metadata and caption requests from fixtures,
# so add/get run without the network. Video D is rate limited; E has no captions.
D, E = "rateLimited", "noCaptions1"
FAKE_YTDLP = r'''#!PYTHON
import json, os, sys
args = sys.argv[1:]
if args == ["--ignore-config", "--version"]:
    print("2026.11.30")
    sys.exit(0)
url = args[args.index("--") + 1]
vid = url.split("v=")[-1] if "v=" in url else url
FX = os.environ["YTMD_FAKE_FX"]
if "playlist" in url:
    print(json.dumps({"_type": "playlist", "entries": [{"id": "A_ID"}, {"id": "D_ID"}, {"id": "A_ID"}, {"id": "B_ID"}, {"id": "bad"}]}))
    sys.exit(0)
if vid == "D_ID":
    print("ERROR: HTTP Error 429: Too Many Requests", file=sys.stderr)
    sys.exit(1)
info = {
    "A_ID": {"id": "A_ID", "title": "Hard things", "channel": "Test", "duration": 610, "upload_date": "20240102",
             "description": "0:00 Intro\n1:00 Naming\n2:00 Off by one", "subtitles": {"en": [{"ext": "json3"}]},
             "chapters": [{"title": "Intro", "start_time": 0, "end_time": 60.0}, {"title": "Naming", "start_time": 60, "end_time": 120}]},
    "B_ID": {"id": "B_ID", "title": "Attention", "uploader": "Lab", "duration": 95.5, "language": "de",
             "automatic_captions": {"de-orig": [{"ext": "vtt"}], "en": [{"ext": "vtt"}]}},
    "E_ID": {"id": "E_ID", "title": "Silent", "channel": "Quiet", "duration": 30, "subtitles": {}, "automatic_captions": {"fr": [{"ext": "vtt"}]}},
}.get(vid)
if info is None:
    print("ERROR: [youtube] " + vid + ": Video unavailable", file=sys.stderr)
    sys.exit(1)
if "--dump-single-json" in args:
    print(json.dumps(info))
    sys.exit(0)
template = args[args.index("-o") + 1]
if vid == "A_ID":
    target, source = template.replace("%(ext)s", "en.json3"), "nn.json3"
else:
    target, source = template.replace("%(ext)s", "de-orig.vtt"), "talk.vtt"
open(target, "w").write(open(os.path.join(FX, source)).read())
'''.replace("A_ID", A).replace("B_ID", B).replace("D_ID", D).replace("E_ID", E)

# Each case is a list of steps; every step runs in both libraries in order.
CASES: dict[str, list[list[str]]] = {
    "empty library": [["list"], ["list", "--json"], ["path"], ["path", "--json"], ["search", "cache"], ["search", "cache", "--json"]],
    "usage errors": [
        [], ["help"], ["--help"], ["--version"], ["nope"], ["help", "nope"], ["help", "search"], ["help", "get"],
        ["list", "--limit", "0"], ["list", "-n"], ["list", "--json=1"], ["list", "foo", "bar"], ["list", "--c"],
        ["search"], ["search", "--c", "3", "a"], ["search", "a", "--match", "x", "--json"],
        ["show", "x", "--json", "--plain"], ["show", "x", "--plain", "--json"], ["show", "x", "--from", "-5"],
        ["show", "x", "--from", "1:60"], ["import"], ["rm", "notanid"], ["rm", "notanid", "--json"],
        ["--foo", "list"], ["list", "-h", "--limit", "x"], ["search", "a", "--", "-b"],
    ],
    "import and browse": [
        ["import", "{fx}/talk.vtt", "--video", A, "--title", "Hard things", "--channel", "Test"],
        ["import", "{fx}/attn.srt", "--video", B, "--title", "Attention", "--json"],
        ["import", "{fx}/nn.json3", "--video", f"https://youtu.be/{C}", "--title", "Neurons", "--channel", "3B1B", "--lang", "de", "--duration", "1:30"],
        ["import", "{fx}/talk.vtt", "--video", A],
        ["import", "{fx}/talk.vtt", "--video", A, "--json"],
        ["import", "{fx}/missing.vtt", "--video", A],
        ["import", "{fx}/talk.vtt", "--video", "not a url"],
        ["import", "{fx}/nn.json3", "--video", C, "--duration", "10", "--force"],
        ["list"], ["list", "--json"], ["list", "hard"], ["list", "%"], ["list", "_"], ["list", "-n", "1", "--offset", "1", "--json"],
        ["info", A], ["info", A, "--json"], ["info", "Attention"], ["info", "Neur", "--json"], ["info", "zzz"], ["info", "a"],
        ["show", A], ["show", A, "--json"], ["show", A, "--plain"], ["show", A, "--from", "1:00", "--to", "2:00"],
        ["show", A, "--from", "1:00", "--to", "1:00"], ["show", f"https://www.youtube.com/watch?v={B}", "--json"],
        ["export", "--json"], ["export", "--video", B, "{tmp}/export"],
    ],
    "search": [
        ["import", "{fx}/talk.vtt", "--video", A, "--title", "Hard things", "--channel", "Test"],
        ["import", "{fx}/attn.srt", "--video", B, "--title", "Attention", "--channel", "Test"],
        ["import", "{fx}/nn.json3", "--video", C, "--title", "Neurons", "--channel", "3B1B"],
        ["search", "cache"], ["search", "cache", "--json"], ["search", "caching", "--match", "any", "--json"],
        ["search", "cache", "invalidation", "--match", "phrase"], ["search", "cache", "--context", "15", "--json"],
        ["search", "cache", "--context", "120"], ["search", "cache", "--diverse", "-n", "2", "--json"],
        ["search", "cache", "--video", B, "--json"], ["search", "cache", "--channel", "3B1B"], ["search", "!!!"],
        ["search", "the", "--channel", " Test ", "-n", "3"], ["search", "weights", "--json"],
    ],
    "evidence": [
        ["import", "{fx}/talk.vtt", "--video", A, "--title", "Hard things", "--channel", "Test"],
        ["import", "{fx}/attn.srt", "--video", B, "--title", "Attention", "--channel", "Test"],
        ["import", "{fx}/nn.json3", "--video", C, "--title", "Neurons", "--duration", "95"],
        ["read", A], ["read", A, "--json"], ["read", A, "--from", "1:00", "--to", "2:30", "--json"],
        ["read", A, "--max-chars", "256", "--json"], ["read", A, "--cursor", "{cursor}", "--max-chars", "256", "--json"],
        ["read", A, "--max-chars", "256"], ["read", A, "--chapter", "1"], ["read", A, "--cursor", "abc"],
        ["read", A, "--cursor", "abc", "--from", "1"], ["read", A, "--chapter", "1", "--to", "5"], ["read", A, "--to", "0"],
        ["read", B, "--cursor", "{cursor}"],
        ["context", A, "--query", "cache"], ["context", A, "--query", "cache", "--json"],
        ["context", A, "--query", "cache", "--query", "naming", "--context", "0", "--json"],
        ["context", A, "--query", "cache", "--max-chars", "256", "--json"], ["context", A, "--query", "!!!"],
        ["context", A, "--query", "zebra", "--query", "cache", "--match", "any", "-n", "1", "--json"],
        ["map", A], ["map", A, "--json"], ["map", A, "--limit", "1", "--json"], ["map", A, "--offset", "9"],
        ["map", B, "--max-chars", "256", "--json"], ["map", C, "--json"],
        ["bundle", A, B, "--query", "cache"], ["bundle", A, B, "--query", "cache", "--json"],
        ["bundle", "--library", "--query", "cache", "--query", "attention", "--json"],
        ["bundle", A, B, C, "--query", "cache", "--max-chars", "300", "--json"],
        ["bundle", A, "--library", "--query", "x"], ["bundle", A, "--query", "!!!"], ["bundle", A, A, "--query", "cache", "--context", "0", "--json"],
        ["bundle", A, B, "--query", "cache", "--out", "{tmp}/b.json"], ["bundle", A, "--query", "cache", "--out", "{tmp}/b.json"],
        ["bundle", A, "--query", "cache", "--out", "{tmp}/b.json", "--overwrite", "--json"],
        ["verify", "{tmp}/b.json"], ["verify", "{tmp}/b.json", "--json"], ["verify", "{tmp}/b.json", "--claims", "{fx}/claims.json", "--json"],
        ["verify", "{fx}/missing.json"], ["verify", "{fx}/claims.json"], ["verify", "{fx}/talk.vtt"],
        ["rm", B], ["verify", "{tmp}/b.json", "--json"],
    ],
    "add and get": [
        ["add", A], ["add", A], ["add", A, "--json"], ["add", A, "--force", "--json"], ["add", A, "--lang", "de"],
        ["get", B], ["get", B, "--json"], ["get", B, "--lang", "en"], ["get", f"https://youtu.be/{B}", "--plain"],
        ["add", D], ["add", D, "--json"], ["add", E], ["add", E, "--json"], ["add", "not a url"],
        ["add", "https://www.youtube.com/playlist?list=PL1"], ["add", "https://www.youtube.com/playlist?list=PL1", "--json"],
        ["add", A, E, "nope", "--json"], ["add", A, "nope"], ["get", A, "--from", "9", "--to", "1"],
        ["info", A, "--json"], ["list"], ["https://www.youtube.com/watch?v=" + A], [A, "--json"],
    ],
    "discover and digest": [
        ["list"], ["__seed_catalog__"],
        ["discover"], ["discover", "--json"], ["discover", "--limit", "2", "--json"], ["discover", "--topic", "AI"],
        ["discover", "--topic", "nothing"], ["discover", "--limit", "26"], ["discover", "--source", "other"],
        ["digest", "{fx}/digest.md", "--videos", A, f"https://youtu.be/{B}", A],
        ["digest", "{fx}/digest.md", "--videos", A, B, "--json"], ["digest", "{fx}/digest.md", "--videos", A],
        ["digest", "{fx}/empty.md", "--videos", A], ["digest", "{fx}/talk.vtt", "--videos", A],
        ["digest", "{fx}/missing.md", "--videos", A], ["digest", "{fx}/digest.md", "--videos", "nope"],
        ["discover", "--unseen", "--json"],
    ],
    "skill": [
        ["skill", "--status"], ["skill", "--status", "--json"], ["skill", "--agent", "claude", "--json"], ["skill"],
        ["skill", "--status"], ["skill", "--agent", "none"], ["skill", "--agent", "none", "--json"], ["skill", "--force"],
        ["skill", "--project", "{tmp}/nope"], ["skill", "--project", "{tmp}", "--agent", "pi"],
        ["__write__", "{tmp}/.agents/skills/ytmd/SKILL.md", "edited"],
        ["skill", "--project", "{tmp}", "--agent", "pi"], ["skill", "--project", "{tmp}", "--status", "--json"],
        ["skill", "--project", "{tmp}", "--agent", "pi", "--force", "--json"], ["skill", "--agent", "bogus"],
    ],
    "doctor": [["__doctor__"]],
    "remove": [
        ["import", "{fx}/talk.vtt", "--video", A, "--title", "Mentions " + B],
        ["import", "{fx}/attn.srt", "--video", B, "--title", "Attention"],
        ["rm", "zzzzzzzzzzz"], ["rm", A[:5]], ["rm", B, "--json"], ["list", "--json"], ["rm", B], ["rm", A],
    ],
}

# Steps where the Rust CLI deliberately differs, with the reason. Reported, not failed.
INTENDED = {
    # Same error code (invalid_bundle); the detail text comes from each language's JSON parser.
    ("evidence", "verify {fx}/talk.vtt"): "JSON parser wording differs; the error code is the same.",
    ("remove", "rm " + B): "Python's rm falls back to a title match, so `rm B` after B is gone deletes A (whose title mentions B). Rust deletes exact IDs only.",
    ("remove", "rm " + A): "Follows from the step above: Python already deleted A.",
}

CATALOG = [
    {"id": vid, "url": f"https://www.youtube.com/watch?v={vid}", "title": title, "channel": "HN",
     "overview": f"About {title}.", "why_hn": "Discussed.", "topic": topic, "shelf_life": life,
     "score": score, "recommenders": recs, "hackertube_url": f"https://hackertube.org/watch/{vid}"}
    for vid, title, topic, life, score, recs in [
        (A, "Hard things", "Programming", "evergreen", 7.5, 3), (B, "Attention", "AI research", "evergreen", 9, 5),
        (C, "Neurons", "AI basics", "evergreen", 9.0, 2), ("zzzzzzzzzz1", "Old news", "AI", "news", 99, 9),
        ("zzzzzzzzzz2", "Nobody", "AI", "evergreen", 50, 0), ("zzzzzzzzzz3", "Straße", "Ströme", "decade", 1e-05, 1),
    ]
]


def seed_catalog(db: Path) -> None:
    import sqlite3
    conn = sqlite3.connect(db)
    conn.executescript("""
        CREATE TABLE IF NOT EXISTS discovery_catalog (source TEXT PRIMARY KEY, fetched_at TEXT NOT NULL, records TEXT NOT NULL);
        CREATE TABLE IF NOT EXISTS digests (path TEXT PRIMARY KEY, sha256 TEXT NOT NULL, recorded_at TEXT NOT NULL);
        CREATE TABLE IF NOT EXISTS digest_videos (path TEXT NOT NULL REFERENCES digests(path), video_id TEXT NOT NULL, PRIMARY KEY(path, video_id));""")
    conn.execute("INSERT OR REPLACE INTO discovery_catalog VALUES ('hackertube', '2026-12-01T00:00:00+00:00', ?)", (json.dumps(CATALOG),))
    conn.commit()
    conn.close()


ISO = re.compile(r"\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d(?:\.\d+)?\+00:00")


def doctor_summary(binary: list[str], env: dict) -> tuple:
    """doctor reports the installation (Python version vs Rust engine, the running
    executable), so compare what it checks rather than its bytes."""
    data = json.loads(run(binary, ["doctor", "--json"], env).stdout)
    human = run(binary, ["doctor"], env)
    keep = {k: data[k] for k in ("version", "fts5", "yt_dlp", "yt_dlp_version", "ok")}
    keep["library"] = Path(data["library"]) == Path(env["YTMD_DIR"]).resolve()
    keep["warnings"] = [w["code"] for w in data["warnings"]]
    keep["age_known"] = data["yt_dlp_age_days"] is not None
    no_ytdlp = run(binary, ["doctor", "--json"], dict(env, PATH="/usr/bin:/bin"))
    return (human.returncode, json.dumps(keep, sort_keys=True), json.loads(no_ytdlp.stdout)["ok"])


def normalize(text: str, library: Path, tmp: Path) -> str:
    for path in (library.resolve(), library):
        text = text.replace(str(path), "<LIB>")
    for path in (tmp.resolve(), tmp):
        text = text.replace(str(path), "<TMP>")
    # Where each tool keeps its skill: SKILL.md beside the script, or inside the binary.
    text = re.sub(r'("packaged": )"[^"]*"', r'\1"<SKILL>"', text)
    text = re.sub(r"(packaged skill: ).*", r"\1<SKILL>", text)
    return ISO.sub("<TIME>", text)


def run(binary: list[str], args: list[str], env: dict) -> subprocess.CompletedProcess:
    return subprocess.run([*binary, *args], capture_output=True, text=True, env=env, timeout=120)


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--rust", default=str(ROOT / "cli/target/debug/ytmd"))
    parser.add_argument("-k", dest="filter", default="")
    parser.add_argument("-v", "--verbose", action="store_true")
    args = parser.parse_args()
    python = [sys.executable, str(ROOT / "ytmd")]
    rust = [args.rust]
    failures, steps, intended = 0, 0, 0
    with tempfile.TemporaryDirectory(prefix="ytmd-conf-") as base:
        base = Path(base)
        fixtures = base / "fixtures"
        fixtures.mkdir()
        (fixtures / "talk.vtt").write_text(VTT)
        (fixtures / "attn.srt").write_text(SRT)
        (fixtures / "nn.json3").write_text(JSON3)
        fake = base / "bin"
        fake.mkdir()
        (fake / "yt-dlp").write_text(FAKE_YTDLP.replace("PYTHON", sys.executable))
        (fake / "yt-dlp").chmod(0o755)
        (fixtures / "digest.md").write_text("# Today\n\nTwo videos worth your time.\n")
        (fixtures / "empty.md").write_text("  \n")
        (fixtures / "claims.json").write_text(json.dumps({"schema_version": 1, "quotes": [
            {"evidence_id": "nope", "quote": "x"}, {"quote": 3}, {"evidence_id": A + ":p0:0:52", "quote": "Use List"}]}))
        for name, case in CASES.items():
            if args.filter not in name:
                continue
            outputs = {}
            for label, binary in (("python", python), ("rust", rust)):
                tmp = base / label / name.replace(" ", "-")
                library = tmp / "library"
                tmp.mkdir(parents=True)
                env = dict(os.environ, YTMD_DIR=str(library), HOME=str(tmp / "home"), COLUMNS="80",
                           PATH=f"{fake}:/usr/bin:/bin", YTMD_FAKE_FX=str(fixtures))
                env.pop("YTMD_LANG", None)
                results = []
                cursor = "none"
                for step in case:
                    if step and step[0] == "__write__":
                        target = Path(step[1].replace("{tmp}", str(tmp)))
                        target.parent.mkdir(parents=True, exist_ok=True)
                        target.write_text(step[2])
                        results.append((0, "", ""))
                        continue
                    if step == ["__doctor__"]:
                        results.append(doctor_summary(binary, env))
                        continue
                    if step == ["__seed_catalog__"]:
                        seed_catalog(library / "ytmd.db")
                        results.append((0, "", ""))
                        continue
                    real = [part.replace("{fx}", str(fixtures)).replace("{tmp}", str(tmp)).replace("{cursor}", cursor) for part in step]
                    p = run(binary, real, env)
                    try:
                        cursor = json.loads(p.stdout).get("next_cursor") or cursor
                    except (ValueError, AttributeError):
                        pass
                    results.append((p.returncode, normalize(p.stdout, library, tmp), normalize(p.stderr, library, tmp)))
                outputs[label] = results
            for index, (step, py, rs) in enumerate(zip(case, outputs["python"], outputs["rust"])):
                steps += 1
                key = (name, " ".join(step))
                if key in INTENDED and py != rs:
                    intended += 1
                    print(f"diff {name}: ytmd {' '.join(step)} (intended: {INTENDED[key]})")
                    continue
                if py == rs:
                    if args.verbose:
                        print(f"ok   {name}: ytmd {' '.join(step)}")
                    continue
                failures += 1
                print(f"FAIL {name}: ytmd {' '.join(step)}")
                for part, a, b in zip(("exit", "stdout", "stderr"), py, rs):
                    if a != b:
                        if part == "exit":
                            print(f"  exit: python {a}, rust {b}")
                        else:
                            diff = difflib.unified_diff(str(a).splitlines(), str(b).splitlines(), "python", "rust", lineterm="", n=1)
                            print("\n".join("  " + line for line in list(diff)[:40]))
    print(f"\n{steps - failures - intended}/{steps} steps identical, {intended} intended differences, {failures} failures")
    return 1 if failures else 0


if __name__ == "__main__":
    sys.exit(main())
