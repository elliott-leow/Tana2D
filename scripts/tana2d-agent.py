#!/usr/bin/env python3
"""Find and reveal Tana2D windows before taking a screenshot or clicking."""
import argparse
import json
import os
import subprocess
import sys
import time

WM = os.getenv("TANA2D_BIN", "/Applications/Tana2D.app/Contents/MacOS/tana2d")


def request(*args):
    reply = subprocess.run([WM, "-m", "strip", *map(str, args)], text=True,
                           capture_output=True, timeout=4)
    if reply.returncode:
        raise RuntimeError(reply.stderr.strip() or reply.stdout.strip() or "Tana2D is unavailable")
    return json.loads(reply.stdout)


def matches(state, text):
    words = text.casefold().split()
    return [w for w in state["windows"]
            if all(word in (w["app"] + " " + w["title"]).casefold() for word in words)]


def reveal(wid, timeout):
    state = request("windows")
    target = next((w for w in state["windows"] if w["id"] == wid), None)
    if not target:
        raise RuntimeError("Window unavailable. List windows again.")
    request("reveal", wid, target["pid"])
    deadline = time.monotonic() + timeout
    while True:
        state = request("windows")
        row = next((w for w in state["windows"] if w["id"] == wid and w["pid"] == target["pid"]), None)
        if not row:
            raise RuntimeError("Window disappeared while moving.")
        if (state["ready"] and not state["paused"] and not state["moving"]
                and state["zoom"] == 1 and row["on_screen"] and row["native"] and row["focused"]):
            if not row.get("accessibility", True):
                row["visual_only"] = True
                row["instruction"] = "Check a fresh screenshot and click the intended field before typing."
            return row
        if time.monotonic() >= deadline:
            raise RuntimeError("Could not verify a focused native window. Inspect the desktop before clicking.")
        time.sleep(.08)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest="command", required=True)
    listing = commands.add_parser("list", help="Search app and window titles")
    listing.add_argument("query", nargs="?", default="")
    show = commands.add_parser("reveal", help="Bring one window into view at 100% and wait for focus")
    show.add_argument("id", type=int)
    show.add_argument("--timeout", type=float, default=5)
    opts = parser.parse_args()
    if opts.command == "list":
        rows = matches(request("windows"), opts.query)
        # Titles refresh asynchronously on a cold start.
        if opts.query and not rows:
            time.sleep(.25)
            rows = matches(request("windows"), opts.query)
        result = {"windows": rows}
    else:
        if not 0 < opts.timeout <= 60:
            parser.error("--timeout must be between 0 and 60 seconds")
        result = reveal(opts.id, opts.timeout)
    print(json.dumps(result, ensure_ascii=False))


if __name__ == "__main__":
    try:
        main()
    except (OSError, ValueError, RuntimeError, subprocess.SubprocessError) as error:
        print(json.dumps({"error": str(error)}), file=sys.stderr)
        sys.exit(1)
