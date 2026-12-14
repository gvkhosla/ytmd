#!/usr/bin/env python3
"""Compare the Rust engine against the Python CLI on the same library.

Read-only on purpose: the script never writes to ~/ytmd. Run it after changing
the engine, so the app cannot drift from the CLI it claims to match.

    python3 tests/parity.py [--cli PATH] [--core PATH]
"""
from __future__ import annotations

import argparse
import json
import os
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent


def run(command: list[str]) -> tuple[int, str, str]:
    result = subprocess.run(command, capture_output=True, text=True, timeout=180)
    return result.returncode, result.stdout, result.stderr


class Comparison:
    def __init__(self) -> None:
        self.checks = 0
        self.failures: list[str] = []

    def equal(self, label: str, expected, actual) -> None:
        self.checks += 1
        if expected != actual:
            self.failures.append(f"{label}\n    cli:  {expected!r}\n    core: {actual!r}")

    def close(self, label: str, expected, actual, tolerance: float = 0.001) -> None:
        self.checks += 1
        if expected is None and actual is None:
            return
        if expected is None or actual is None or abs(expected - actual) > tolerance:
            self.failures.append(f"{label}\n    cli:  {expected!r}\n    core: {actual!r}")


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--cli", default=os.environ.get("YTMD_CLI", "ytmd"))
    parser.add_argument("--core", default=str(ROOT.parent / "core" / "target" / "release" / "ytmd-core"))
    parser.add_argument("--library", default=os.environ.get("YTMD_DIR", str(Path.home() / "ytmd")))
    args = parser.parse_args()

    if not Path(args.library).joinpath("ytmd.db").exists():
        print(f"No library at {args.library}; nothing to compare.", file=sys.stderr)
        return 0

    comparison = Comparison()

    def cli_json(*extra: str):
        code, out, err = run([args.cli, *extra, "--json"])
        if code != 0:
            raise SystemExit(f"{args.cli} {' '.join(extra)} failed ({code}): {err.strip()}")
        return json.loads(out)

    def core(request: dict):
        code, out, err = run([args.core, json.dumps(request)])
        payload = json.loads(out)
        if not payload.get("ok"):
            raise SystemExit(f"core {request['cmd']} failed: {payload.get('error')}")
        return payload["data"]

    def cli_passages(key: str):
        """Every passage of a video, following read cursors to the end.

        A page can split a passage mid-text, so continuation items are stitched
        back onto the passage they belong to before comparing.
        """
        pages = []
        cursor = None
        while True:
            extra = ["read", key, "--max-chars", "100000"]
            if cursor:
                extra += ["--cursor", cursor]
            page = cli_json(*extra)
            pages.append(page)
            cursor = page.get("next_cursor")
            if not cursor:
                break
        stitched: list[tuple] = []
        for page in pages:
            for item in page["passages"]:
                row = (item["start"], item["end"], item["text"], item["url"], item["chapters"])
                if stitched and item.get("partial") and stitched[-1][0] == item["start"] and stitched[-1][1] == item["end"]:
                    previous = stitched[-1]
                    stitched[-1] = (previous[0], previous[1], previous[2] + item["text"], previous[3], previous[4])
                else:
                    stitched.append(row)
        return stitched

    # ---- library listing -------------------------------------------------
    cli_rows = cli_json("list", "--limit", "100")
    core_rows = core({"cmd": "list", "library": args.library, "limit": 100})["videos"]
    comparison.equal("list: id order", [row["id"] for row in cli_rows], [row["id"] for row in core_rows])
    comparison.equal("list: titles", [row["title"] for row in cli_rows], [row["title"] for row in core_rows])
    comparison.equal("list: channels", [row["channel"] for row in cli_rows], [row["channel"] for row in core_rows])
    comparison.equal("list: languages", [row["lang"] for row in cli_rows], [row["lang"] for row in core_rows])
    comparison.equal("list: caption kinds", [row["captions"] for row in cli_rows], [row["captions"] for row in core_rows])

    # ---- per-video metadata, chapters, passages --------------------------
    for row in cli_rows:
        key = row["id"]
        cli_info = cli_json("info", key)
        core_info = core({"cmd": "info", "library": args.library, "video": key})
        for field in ("id", "title", "url", "channel", "uploaded_at", "captions", "lang", "caption_format", "ingested_at"):
            comparison.equal(f"info[{key}].{field}", cli_info[field], core_info[field])
        comparison.close(f"info[{key}].duration_s", cli_info["duration_s"], core_info["duration_s"])
        comparison.equal(
            f"info[{key}].chapters",
            [(c["number"], c["start"], c["title"], c["end"], c["url"]) for c in cli_info["chapters"]],
            [(c["number"], c["start"], c["title"], c["end"], c["url"]) for c in core_info["chapters"]],
        )

        # Full sequential read, then compare every cited passage.
        expected = cli_passages(key)
        core_transcript = core({"cmd": "transcript", "library": args.library, "video": key})
        actual = [(p["start"], p["end"], p["text"], p["url"], p["chapters"]) for p in core_transcript["passages"]]
        comparison.equal(f"read[{key}].passage_count", len(expected), len(actual))
        comparison.equal(f"read[{key}].passages", expected, actual)

    # ---- markdown regeneration ------------------------------------------
    # Compare against freshly exported Markdown, not whatever is on disk: the
    # library's .md files are a generated view and may predate a re-ingest.
    export_dir = Path(tempfile.mkdtemp(prefix="ytmd-parity-"))
    code, out, err = run([args.cli, "export", str(export_dir), "--json"])
    if code != 0:
        raise SystemExit(f"{args.cli} export failed ({code}): {err.strip()}")
    for row in cli_rows:
        key = row["id"]
        path = export_dir / f"{key}.md"
        if not path.exists():
            comparison.failures.append(f"markdown[{key}] missing from the CLI export")
            continue
        cli_markdown = path.read_text(encoding="utf-8")
        core_markdown = core({"cmd": "markdown", "library": args.library, "video": key})["markdown"]
        comparison.equal(f"markdown[{key}]", cli_markdown, core_markdown)
    shutil.rmtree(export_dir, ignore_errors=True)

    # ---- search ----------------------------------------------------------
    searches = [
        (["search", "the", "--limit", "5"], {"cmd": "search", "library": args.library, "query": "the", "limit": 5, "context": 0}),
        (["search", "javascript", "--match", "any", "--limit", "5", "--context", "0"], {"cmd": "search", "library": args.library, "query": "javascript", "match": "any", "limit": 5, "context": 0}),
        (["search", "code", "--limit", "3", "--context", "15"], {"cmd": "search", "library": args.library, "query": "code", "limit": 3, "context": 15}),
        (["search", "the", "--diverse", "--limit", "4", "--context", "0"], {"cmd": "search", "library": args.library, "query": "the", "diverse": True, "limit": 4, "context": 0}),
    ]
    for cli_args, request in searches:
        cli_hits = cli_json(*cli_args)
        core_hits = core(request)["hits"]
        label = "search " + " ".join(cli_args[1:])
        comparison.equal(f"{label}: count", len(cli_hits), len(core_hits))
        comparison.equal(
            f"{label}: ranking",
            [(h["video_id"], h["start"], h["text"]) for h in cli_hits],
            [(h["video_id"], h["start"], h["text"]) for h in core_hits],
        )
        comparison.equal(
            f"{label}: context spans",
            [(h.get("context", {}).get("start"), h.get("context", {}).get("end"), h.get("context", {}).get("text")) for h in cli_hits],
            [(h.get("context", {}).get("start"), h.get("context", {}).get("end"), h.get("context", {}).get("text")) for h in core_hits],
        )

    # ---- map -------------------------------------------------------------
    for row in cli_rows[:3]:
        key = row["id"]
        cli_map = cli_json("map", key, "--limit", "4", "--max-chars", "2000")
        core_map = core({"cmd": "map", "library": args.library, "video": key, "limit": 4, "max_chars": 2000})
        comparison.equal(f"map[{key}].section_kind", cli_map["section_kind"], core_map["section_kind"])
        comparison.equal(f"map[{key}].total_sections", cli_map["total_sections"], core_map["total_sections"])
        comparison.equal(
            f"map[{key}].sections",
            [(s["number"], s["start"], s["end"], s["title"], s["caption_chars"], s["preview"]) for s in cli_map["sections"]],
            [(s["number"], s["start"], s["end"], s["title"], s["caption_chars"], s["preview"]) for s in core_map["sections"]],
        )
        comparison.equal(f"map[{key}].preview_budget", cli_map["preview_budget"]["used_chars"], core_map["preview_budget"]["used_chars"])

    print(f"compared {comparison.checks} values across {len(cli_rows)} saved videos")
    if comparison.failures:
        labels = [failure.splitlines()[0] for failure in comparison.failures]
        print(f"\n{len(comparison.failures)} mismatches:", file=sys.stderr)
        for label in labels:
            print(f"  {label}", file=sys.stderr)
        print("", file=sys.stderr)
        for failure in comparison.failures[:6]:
            print(failure, file=sys.stderr)
            print("", file=sys.stderr)
        return 1
    print("parity: identical")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
